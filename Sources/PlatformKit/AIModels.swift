import Foundation

/// Token usage reported by a chat completion response.
public struct AIUsage: Sendable, Equatable {
    public let promptTokens: Int
    public let completionTokens: Int
    public let totalTokens: Int
    public let cacheHitTokens: Int

    /// Defensive upper bound per token field. Provider responses are clamped
    /// before any arithmetic so a malformed/huge usage object cannot overflow
    /// Swift's `Int` and crash the app.
    static let maximumTokenComponent = 1_000_000_000
    static let maximumTotalTokens = maximumTokenComponent * 2

    public init(
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int? = nil,
        cacheHitTokens: Int = 0
    ) {
        let safePrompt = min(max(promptTokens, 0), Self.maximumTokenComponent)
        let safeCompletion = min(max(completionTokens, 0), Self.maximumTokenComponent)
        let derivedTotal = safePrompt + safeCompletion
        self.promptTokens = safePrompt
        self.completionTokens = safeCompletion
        self.totalTokens = min(max(totalTokens ?? derivedTotal, 0), Self.maximumTotalTokens)
        self.cacheHitTokens = min(max(cacheHitTokens, 0), safePrompt)
    }
}

public struct AIChatResult: Sendable, Equatable {
    public let text: String
    public let model: String
    public let provider: AIProvider
    public let usage: AIUsage?

    public init(text: String, model: String, provider: AIProvider, usage: AIUsage?) {
        self.text = text
        self.model = model
        self.provider = provider
        self.usage = usage
    }
}

/// One usage meter returned by the OpenCode GO usage endpoint.
public struct AIQuotaWindow: Sendable, Equatable {
    public let status: String
    public let percent: Int
    public let resetsAt: Date?

    public init(status: String, percent: Int, resetsAt: Date?) {
        self.status = status
        self.percent = min(max(percent, 0), 100)
        self.resetsAt = resetsAt
    }

    public var isRateLimited: Bool {
        status.lowercased() == "rate-limited" || percent >= 100
    }

    public var consumedFraction: Double {
        Double(percent) / 100.0
    }
}

public struct OpenCodeUsageSnapshot: Sendable, Equatable {
    public let rolling: AIQuotaWindow
    public let weekly: AIQuotaWindow
    public let monthly: AIQuotaWindow

    public init(rolling: AIQuotaWindow, weekly: AIQuotaWindow, monthly: AIQuotaWindow) {
        self.rolling = rolling
        self.weekly = weekly
        self.monthly = monthly
    }
}

public struct DeepSeekBalanceInfo: Sendable, Equatable {
    public let currency: String
    public let totalBalance: Decimal
    public let grantedBalance: Decimal
    public let toppedUpBalance: Decimal

    public init(
        currency: String,
        totalBalance: Decimal,
        grantedBalance: Decimal,
        toppedUpBalance: Decimal
    ) {
        self.currency = currency
        self.totalBalance = totalBalance
        self.grantedBalance = grantedBalance
        self.toppedUpBalance = toppedUpBalance
    }
}

public struct DeepSeekBalanceSnapshot: Sendable, Equatable {
    public let isAvailable: Bool
    public let balances: [DeepSeekBalanceInfo]

    public init(isAvailable: Bool, balances: [DeepSeekBalanceInfo]) {
        self.isAvailable = isAvailable
        self.balances = balances
    }
}

public enum AIError: Error, LocalizedError, Sendable, Equatable {
    case missingKey
    case unauthorized
    case forbidden(String?)
    case rateLimited(String?)
    case httpStatus(Int, String?)
    case invalidResponse
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey:
            return "请先在设置中绑定 AI API Key。"
        case .unauthorized:
            return "API Key 无效或已过期，请检查设置。"
        case .forbidden(let message):
            if let message, !message.isEmpty {
                return "当前 API Key 无权访问：\(message)"
            }
            return "当前 API Key 无权访问该服务或模型。"
        case .rateLimited(let message):
            if let message, !message.isEmpty {
                return "AI 服务请求过于频繁或额度已用尽：\(message)"
            }
            return "AI 服务请求过于频繁或额度已用尽，请稍后重试。"
        case .httpStatus(let code, let message):
            if let message, !message.isEmpty {
                return "AI 服务返回 HTTP \(code)：\(message)"
            }
            return "AI 服务返回 HTTP \(code)。"
        case .invalidResponse:
            return "无法解析 AI 服务的响应。"
        case .emptyResponse:
            return "AI 未返回内容，请重试。"
        }
    }
}

/// Shared AI provider user-facing copy.
public enum AICopy {
    public static func providerTitle(_ provider: AIProvider) -> String {
        provider.displayName
    }
}
