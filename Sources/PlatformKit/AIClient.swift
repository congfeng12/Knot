import Foundation

/// Parsed chat-completion payload before it is wrapped with provider metadata.
public struct AIChatPayload: Sendable, Equatable {
    public let text: String
    public let model: String
    public let usage: AIUsage?

    public init(text: String, model: String, usage: AIUsage?) {
        self.text = text
        self.model = model
        self.usage = usage
    }
}

/// Real HTTP client for the supported AI providers and their usage/quota
/// endpoints. Pure parsing functions are public so tests can exercise response
/// shapes without network access.
public enum AIClient {
    public static let openCodeSessionID = "ses_" + UUID().uuidString

    /// Dedicated session: never follows redirects (so a provider redirect can
    /// never forward the Bearer API key to another host) and bounds total
    /// resource time instead of only the idle timeout.
    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(
            configuration: configuration,
            delegate: AIRedirectRejectingDelegate(),
            delegateQueue: nil
        )
    }()

    private static let modelCache = OpenCodeModelCache()

    private static let openCodeChatPath = "https://opencode.ai/inference/go/openai/v1/chat/completions"
    private static let openCodeModelsPath = "https://opencode.ai/inference/go/v1/models"
    private static let openCodeUsagePath = "https://opencode.ai/inference/go/v1/usage"
    private static let deepSeekChatPath = "https://api.deepseek.com/chat/completions"
    private static let deepSeekBalancePath = "https://api.deepseek.com/user/balance"

    // MARK: - Chat

    /// Sends one non-streaming chat completion request and returns the text
    /// plus token usage. The provider key is only placed in the Authorization
    /// header and is never logged.
    public static func chat(
        provider: AIProvider,
        apiKey: String,
        systemPrompt: String,
        userPrompt: String,
        model: String? = nil,
        session: URLSession = AIClient.defaultSession
    ) async throws -> AIChatResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingKey }

        let resolvedModel: String
        let endpointPath: String
        switch provider {
        case .openCodeGo:
            if let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                resolvedModel = try await Self.modelCache.resolve(apiKey: key, session: session)
            }
            endpointPath = openCodeChatPath
        case .deepSeek:
            let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            resolvedModel = trimmed.isEmpty ? provider.defaultModel : trimmed
            endpointPath = deepSeekChatPath
        }

        let endpoint = try requireURL(endpointPath)
        var messages: [[String: String]] = []
        if !systemPrompt.isEmpty {
            messages.append(["role": "system", "content": SecretRedactor.redact(systemPrompt)])
        }
        // Redact credential-shaped strings before any repository diff or
        // commit text leaves the machine for a third-party AI provider.
        let safeUserPrompt = SecretRedactor.redact(userPrompt)
        messages.append(["role": "user", "content": safeUserPrompt])
        let body: [String: Any] = [
            "model": resolvedModel,
            "messages": messages,
            "stream": false,
        ]
        var request = makeRequest(url: endpoint, apiKey: key, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .openCodeGo {
            request.setValue(openCodeSessionID, forHTTPHeaderField: "x-opencode-session")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60

        let data = try await send(request, session: session)
        let payload = try parseChatResponse(data, requestedModel: resolvedModel)
        return AIChatResult(
            text: payload.text,
            model: payload.model,
            provider: provider,
            usage: payload.usage
        )
    }

    /// Fetches the Go model catalog and picks a chat model. Prefers Kimi K3
    /// when present, otherwise the first chat model returned by the account.
    public static func resolveOpenCodeModel(
        apiKey: String,
        session: URLSession = AIClient.defaultSession
    ) async throws -> String {
        let url = try requireURL(openCodeModelsPath)
        let request = makeRequest(url: url, apiKey: apiKey, method: "GET")
        let data = try await send(request, session: session)
        let ids = try parseOpenCodeModels(data)
        if let preferred = ids.first(where: { $0 == "kimi-k3" }) { return preferred }
        if let kimi = ids.first(where: { $0.localizedCaseInsensitiveContains("kimi") }) {
            return kimi
        }
        guard let first = ids.first else { throw AIError.invalidResponse }
        return first
    }

    // MARK: - Quota

    /// OpenCode GO usage: 5-hour rolling, weekly and monthly meters.
    public static func fetchOpenCodeUsage(
        apiKey: String,
        session: URLSession = AIClient.defaultSession
    ) async throws -> OpenCodeUsageSnapshot {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingKey }
        let url = try requireURL(openCodeUsagePath)
        var request = makeRequest(url: url, apiKey: key, method: "GET")
        request.timeoutInterval = 20
        let data = try await send(request, session: session)
        return try parseOpenCodeUsage(data)
    }

    /// DeepSeek official account balance.
    public static func fetchDeepSeekBalance(
        apiKey: String,
        session: URLSession = AIClient.defaultSession
    ) async throws -> DeepSeekBalanceSnapshot {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingKey }
        let url = try requireURL(deepSeekBalancePath)
        var request = makeRequest(url: url, apiKey: key, method: "GET")
        request.timeoutInterval = 20
        let data = try await send(request, session: session)
        return try parseDeepSeekBalance(data)
    }

    // MARK: - Parsing

    public static func parseChatResponse(
        _ data: Data,
        requestedModel: String
    ) throws -> AIChatPayload {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first else {
            throw AIError.invalidResponse
        }
        var text: String?
        if let message = first["message"] as? [String: Any] {
            if let content = message["content"] as? String {
                text = content
            } else if let parts = message["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined()
            }
        }
        if text == nil, let legacy = first["text"] as? String {
            text = legacy
        }
        guard let rawText = text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw AIError.invalidResponse
        }
        guard !rawText.isEmpty else { throw AIError.emptyResponse }

        let model = object["model"] as? String ?? requestedModel
        let usage = parseUsage(object["usage"] as? [String: Any])
        return AIChatPayload(text: rawText, model: model, usage: usage)
    }

    public static func parseOpenCodeUsage(_ data: Data) throws -> OpenCodeUsageSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = root["usage"] as? [String: Any] else {
            throw AIError.invalidResponse
        }
        return OpenCodeUsageSnapshot(
            rolling: try parseQuotaWindow(usage["rolling"]),
            weekly: try parseQuotaWindow(usage["weekly"]),
            monthly: try parseQuotaWindow(usage["monthly"])
        )
    }

    public static func parseDeepSeekBalance(_ data: Data) throws -> DeepSeekBalanceSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIError.invalidResponse
        }
        let isAvailable: Bool
        if let value = root["is_available"] as? Bool {
            isAvailable = value
        } else if let value = root["is_available"] as? NSNumber {
            isAvailable = value.boolValue
        } else {
            isAvailable = false
        }
        let rawInfos = root["balance_infos"] as? [[String: Any]] ?? []
        let balances = rawInfos.map { info -> DeepSeekBalanceInfo in
            DeepSeekBalanceInfo(
                currency: (info["currency"] as? String ?? "CNY").uppercased(),
                totalBalance: parseDecimal(info["total_balance"]),
                grantedBalance: parseDecimal(info["granted_balance"]),
                toppedUpBalance: parseDecimal(info["topped_up_balance"])
            )
        }
        return DeepSeekBalanceSnapshot(isAvailable: isAvailable, balances: balances)
    }

    public static func parseOpenCodeModels(_ data: Data) throws -> [String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            throw AIError.invalidResponse
        }
        var ids: [String] = []
        var seen = Set<String>()
        for item in items {
            if let type = item["type"] as? String, type.lowercased() != "chat" { continue }
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            if seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    // MARK: - Internals

    private static func parseQuotaWindow(_ raw: Any?) throws -> AIQuotaWindow {
        guard let dict = raw as? [String: Any] else {
            throw AIError.invalidResponse
        }
        let status = dict["status"] as? String ?? "ok"
        var percent = 0
        if let number = dict["percent"] as? NSNumber {
            percent = number.intValue
        } else if let text = dict["percent"] as? String, let value = Int(text) {
            percent = value
        }
        let resetsAt = parseISO8601(dict["resetsAt"] as? String)
        return AIQuotaWindow(status: status, percent: percent, resetsAt: resetsAt)
    }

    private static func parseUsage(_ raw: [String: Any]?) -> AIUsage? {
        guard let raw else { return nil }
        let prompt = intValue(raw["prompt_tokens"])
        let completion = intValue(raw["completion_tokens"])
        let total = intValue(raw["total_tokens"])
        var cacheHit = intValue(raw["prompt_cache_hit_tokens"])
        if cacheHit == 0,
           let details = raw["prompt_tokens_details"] as? [String: Any] {
            cacheHit = intValue(details["cached_tokens"])
        }
        guard prompt > 0 || completion > 0 || total > 0 else { return nil }
        return AIUsage(
            promptTokens: prompt,
            completionTokens: completion,
            totalTokens: total > 0 ? total : nil,
            cacheHitTokens: cacheHit
        )
    }

    private static func intValue(_ raw: Any?) -> Int {
        if let number = raw as? NSNumber { return number.intValue }
        if let text = raw as? String { return Int(text) ?? 0 }
        return 0
    }

    private static func parseDecimal(_ raw: Any?) -> Decimal {
        if let number = raw as? NSNumber {
            return Decimal(string: number.stringValue, locale: Locale(identifier: "en_US_POSIX")) ?? .zero
        }
        if let text = raw as? String {
            return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? .zero
        }
        return .zero
    }

    private static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func requireURL(_ string: String) throws -> URL {
        guard let url = URL(string: string) else { throw AIError.invalidResponse }
        return url
    }

    private static func makeRequest(url: URL, apiKey: String, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static let userAgent: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return "Knot/\(version)"
    }()

    private static func send(_ request: URLRequest, session: URLSession) async throws -> Data {
        let data: Data
        let http: HTTPURLResponse
        do {
            let result = try await HTTPResponseReader.read(
                request,
                session: session,
                maxBytes: 4 * 1024 * 1024,
                redirectPolicy: .rejectAll
            )
            data = result.data
            http = result.response
        } catch is HTTPResponseLimitError {
            throw AIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = errorMessage(from: data)
            switch http.statusCode {
            case 401: throw AIError.unauthorized
            case 403: throw AIError.forbidden(message)
            case 429: throw AIError.rateLimited(message)
            default: throw AIError.httpStatus(http.statusCode, message)
            }
        }
        return data
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let error = object["error"] as? [String: Any] {
            if let message = error["message"] as? String, !message.isEmpty { return message }
            if let type = error["type"] as? String, !type.isEmpty { return type }
        }
        if let error = object["error"] as? String, !error.isEmpty { return error }
        if let message = object["message"] as? String, !message.isEmpty { return message }
        return nil
    }
}

// MARK: - Session + model cache helpers

/// Blocks HTTP redirects so an `Authorization: Bearer` header can never be
/// replayed to a different host by a 3xx response.
private final class AIRedirectRejectingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Caches the OpenCode Go model selected from `/v1/models` so repeated AI
/// actions do not each pay for an extra catalog request.
private actor OpenCodeModelCache {
    private var cachedFingerprint: Int?
    private var cachedModel: String?

    func resolve(apiKey: String, session: URLSession) async throws -> String {
        let fingerprint = apiKey.hashValue
        if cachedFingerprint == fingerprint, let cachedModel {
            return cachedModel
        }
        do {
            let model = try await AIClient.resolveOpenCodeModel(apiKey: apiKey, session: session)
            cachedFingerprint = fingerprint
            cachedModel = model
            return model
        } catch AIError.unauthorized {
            throw AIError.unauthorized
        } catch {
            // The catalog endpoint can be unavailable (for example a service
            // account key without Models read permission). Fall back to the
            // documented default model so the chat request can still proceed.
            return AIProvider.openCodeGo.defaultModel
        }
    }
}
