import Foundation
import PlatformKit

/// Self checks for the AI provider parsing, quota models and DeepSeek usage
/// ledger. None of these checks touch the network or the login Keychain.
public enum AIChecks {
    public static func run(_ c: Checker) async {
        await parsingChecks(c)
        await pricingAndLedgerChecks(c)
        await redactionAndOverflowChecks(c)
        if let key = ProcessInfo.processInfo.environment["OPENCODE_GO_API_KEY"],
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await liveOpenCodeChecks(c, apiKey: key)
        }
    }

    /// Opt-in live integration check (run with OPENCODE_GO_API_KEY set).
    /// Never prints the API key or request headers; skipped in normal test runs.
    private static func liveOpenCodeChecks(_ c: Checker, apiKey: String) async {
        await c.run("AI OpenCode GO live") {
            do {
                let usage = try await AIClient.fetchOpenCodeUsage(apiKey: apiKey)
                c.check("live usage rolling percent valid", (0...100).contains(usage.rolling.percent))
                c.check("live usage weekly percent valid", (0...100).contains(usage.weekly.percent))
                c.check("live usage monthly percent valid", (0...100).contains(usage.monthly.percent))
                c.check("live usage rolling reset present", usage.rolling.resetsAt != nil)
                print("  live usage: rolling=\(usage.rolling.percent)% weekly=\(usage.weekly.percent)% monthly=\(usage.monthly.percent)%")

                let model = try await AIClient.resolveOpenCodeModel(apiKey: apiKey)
                c.check("live OpenCode model resolved", !model.isEmpty)
                print("  live model: \(model)")

                let result = try await AIClient.chat(
                    provider: .openCodeGo,
                    apiKey: apiKey,
                    systemPrompt: "You are a terse assistant.",
                    userPrompt: "Reply with exactly: OK",
                    model: nil
                )
                c.check("live chat returns text", !result.text.isEmpty)
                c.equal("live chat provider", result.provider, .openCodeGo)
                c.check("live chat model non-empty", !result.model.isEmpty)
                c.check("live chat usage present", result.usage != nil)
                let preview = result.text.replacingOccurrences(of: "\n", with: " ")
                print("  live chat: model=\(result.model) text=\(preview.prefix(60)) usage=\(result.usage.map { "\($0.totalTokens) tokens" } ?? "none")")

                let cachedResult = try await AIClient.chat(
                    provider: .openCodeGo,
                    apiKey: apiKey,
                    systemPrompt: "You are a terse assistant.",
                    userPrompt: "Reply with exactly: OK",
                    model: nil
                )
                c.check("live chat second call succeeds (cached model)", !cachedResult.text.isEmpty)
            } catch {
                c.check("live OpenCode GO checks failed: \(error.localizedDescription)", false)
            }
        }
    }

    private static func parsingChecks(_ c: Checker) async {
        await c.run("AI quota parsing") {
            let usageJSON = """
            {
              "usage": {
                "rolling": { "status": "ok", "percent": 30, "resetsAt": "2026-11-21T15:00:00.000Z" },
                "weekly": { "status": "rate-limited", "percent": 100, "resetsAt": "2026-11-23T00:00:00.000Z" },
                "monthly": { "status": "ok", "percent": 50, "resetsAt": "2026-12-01T00:00:00.000Z" }
              }
            }
            """
            let usage = try AIClient.parseOpenCodeUsage(Data(usageJSON.utf8))
            c.equal("rolling percent", usage.rolling.percent, 30)
            c.equal("rolling status", usage.rolling.status, "ok")
            c.check("rolling reset date parsed", usage.rolling.resetsAt != nil)
            c.equal("weekly is rate limited", usage.weekly.isRateLimited, true)
            c.equal("monthly consumed fraction", usage.monthly.consumedFraction, 0.5)
            c.equal(
                "rolling reset timestamp",
                Int(usage.rolling.resetsAt?.timeIntervalSince1970 ?? 0),
                1_795_273_200
            )

            let balanceJSON = """
            {
              "is_available": true,
              "balance_infos": [
                {
                  "currency": "CNY",
                  "total_balance": "110.00",
                  "granted_balance": "10.00",
                  "topped_up_balance": "100.00"
                }
              ]
            }
            """
            let balance = try AIClient.parseDeepSeekBalance(Data(balanceJSON.utf8))
            c.equal("deepseek balance available", balance.isAvailable, true)
            c.equal("deepseek balance count", balance.balances.count, 1)
            c.equal("deepseek balance currency", balance.balances.first?.currency, "CNY")
            c.equal(
                "deepseek total balance",
                balance.balances.first?.totalBalance,
                Decimal(string: "110.00")
            )
            c.equal(
                "deepseek granted balance",
                balance.balances.first?.grantedBalance,
                Decimal(string: "10.00")
            )
            c.equal(
                "deepseek topped up balance",
                balance.balances.first?.toppedUpBalance,
                Decimal(string: "100.00")
            )

            let unavailable = try AIClient.parseDeepSeekBalance(
                Data("{\"is_available\":false,\"balance_infos\":[]}".utf8)
            )
            c.equal("unavailable balance flag", unavailable.isAvailable, false)
            c.equal("empty balance list", unavailable.balances.count, 0)

            let malformedThrew: Bool
            do {
                _ = try AIClient.parseOpenCodeUsage(Data("{}".utf8))
                malformedThrew = false
            } catch {
                malformedThrew = true
            }
            c.check("malformed usage throws", malformedThrew)

            let modelsJSON = """
            {
              "object": "list",
              "data": [
                { "id": "text-embedding-3-small", "type": "embedding" },
                { "id": "kimi-k3", "type": "chat" },
                { "id": "glm-5.3", "type": "chat" },
                { "id": "jev-1.14", "type": "decision" },
                { "id": "legacy-model" }
              ]
            }
            """
            let models = try AIClient.parseOpenCodeModels(Data(modelsJSON.utf8))
            c.equal("chat models keep order and skip non-chat", models, ["kimi-k3", "glm-5.3", "legacy-model"])

            let chatJSON = """
            {
              "model": "deepseek-flash",
              "choices": [
                {
                  "message": { "role": "assistant", "content": "  Hello\\nWorld  " }
                }
              ],
              "usage": {
                "prompt_tokens": 7,
                "completion_tokens": 11,
                "total_tokens": 18,
                "prompt_cache_hit_tokens": 3,
                "prompt_tokens_details": { "cached_tokens": 3 }
              }
            }
            """
            let chat = try AIClient.parseChatResponse(Data(chatJSON.utf8), requestedModel: "deepseek-chat")
            c.equal("chat content trimmed", chat.text, "Hello\nWorld")
            c.equal("chat model from response", chat.model, "deepseek-flash")
            c.equal("chat prompt tokens", chat.usage?.promptTokens, 7)
            c.equal("chat completion tokens", chat.usage?.completionTokens, 11)
            c.equal("chat total tokens", chat.usage?.totalTokens, 18)
            c.equal("chat cache hit tokens", chat.usage?.cacheHitTokens, 3)

            let partsJSON = """
            {
              "choices": [
                { "message": { "content": [
                  { "type": "text", "text": "Part A" },
                  { "type": "text", "text": " Part B" }
                ] } }
              ]
            }
            """
            let parts = try AIClient.parseChatResponse(Data(partsJSON.utf8), requestedModel: "fallback")
            c.equal("content parts are joined", parts.text, "Part A Part B")
            c.equal("requested model fallback", parts.model, "fallback")
            c.equal("missing usage tolerated", parts.usage == nil, true)

            var emptyThrew = false
            do {
                _ = try AIClient.parseChatResponse(
                    Data("{\"choices\":[{\"message\":{\"content\":\"   \"}}]}".utf8),
                    requestedModel: "m"
                )
            } catch AIError.emptyResponse {
                emptyThrew = true
            } catch {
                emptyThrew = false
            }
            c.check("empty chat content throws emptyResponse", emptyThrew)
        }
    }

    private static func redactionAndOverflowChecks(_ c: Checker) async {
        await c.run("AI redaction and overflow safety") {
            let huge = AIUsage(promptTokens: Int.max, completionTokens: Int.max)
            c.equal("huge prompt tokens are clamped", huge.promptTokens, 1_000_000_000)
            c.equal("huge completion tokens are clamped", huge.completionTokens, 1_000_000_000)
            c.equal("huge total tokens are clamped", huge.totalTokens, 2_000_000_000)
            c.equal("cache hit is clamped to prompt", huge.cacheHitTokens, 0)

            let hugeJSON = """
            {
              "choices": [ { "message": { "content": "ok" } } ],
              "usage": {
                "prompt_tokens": 9223372036854775807,
                "completion_tokens": 9223372036854775807
              }
            }
            """
            let parsed = try AIClient.parseChatResponse(Data(hugeJSON.utf8), requestedModel: "m")
            c.equal("overflowing usage does not trap", parsed.usage?.totalTokens ?? -1, 2_000_000_000)

            let openCodeKey = "oc_sk_" + String(repeating: "a", count: 32)
            let redacted = SecretRedactor.redact("Authorization: Bearer \(openCodeKey)")
            c.check("OpenCode key is redacted", !redacted.contains(openCodeKey))
            c.check("OpenCode key is detected", SecretRedactor.containsSecrets(openCodeKey))
            let samplePrompt = "token: ghp_" + String(repeating: "b", count: 36)
            c.check("prompt secret is redacted idempotently", SecretRedactor.redact(redacted) == redacted)
            c.check("GitHub token redaction still works", !SecretRedactor.redact(samplePrompt).contains("ghp_bbbb"))
        }
    }

    private static func pricingAndLedgerChecks(_ c: Checker) async {
        await c.run("AI DeepSeek pricing and ledger") {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            let peakDate = formatter.date(from: "2026-12-18T02:00:00Z") ?? Date()
            let offPeakDate = formatter.date(from: "2026-12-18T04:30:00Z") ?? Date()
            c.equal("weekday morning is peak", DeepSeekPricing.isPeakHour(peakDate), true)
            c.equal("weekday lunch is off-peak", DeepSeekPricing.isPeakHour(offPeakDate), false)

            let peakCost = DeepSeekPricing.costCNY(
                model: "deepseek-flash",
                promptTokens: 1_000_000,
                completionTokens: 200_000,
                cacheHitTokens: 400_000,
                date: peakDate
            )
            c.equal("flash peak cost", peakCost, Decimal(string: "2.816"))
            let offPeakCost = DeepSeekPricing.costCNY(
                model: "deepseek-flash",
                promptTokens: 1_000_000,
                completionTokens: 200_000,
                cacheHitTokens: 400_000,
                date: offPeakDate
            )
            c.equal("flash off-peak cost is half", offPeakCost, Decimal(string: "1.408"))

            let proCost = DeepSeekPricing.costCNY(
                model: "deepseek-v4-pro",
                promptTokens: 1_000_000,
                completionTokens: 100_000,
                cacheHitTokens: 0,
                date: peakDate
            )
            // 9.0 input + 27.0 * 0.1 output = 11.7 CNY
            c.equal("pro peak cost", proCost, Decimal(string: "11.7"))

            let container = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-fixture-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: container) }
            let ledger = DeepSeekUsageLedger(
                fileURL: container.appendingPathComponent("ai-usage.json")
            )
            let usage = AIUsage(
                promptTokens: 100,
                completionTokens: 50,
                totalTokens: 150,
                cacheHitTokens: 20
            )
            c.check("first record saves", ledger.record(model: "deepseek-flash", usage: usage, date: peakDate))
            c.check("second record saves", ledger.record(model: "deepseek-flash", usage: usage, date: peakDate.addingTimeInterval(3600)))
            c.check("previous day record saves", ledger.record(
                model: "deepseek-flash",
                usage: usage,
                date: peakDate.addingTimeInterval(-24 * 3600)
            ))

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let today = ledger.today(now: peakDate, calendar: calendar)
            c.equal("today request count", today.requests, 2)
            c.equal("today total tokens", today.totalTokens, 300)
            c.equal("today prompt tokens", today.promptTokens, 200)
            c.equal("today completion tokens", today.completionTokens, 100)
            c.check("today cost sums both requests", today.costCNY > 0)
            let expectedCost = DeepSeekPricing.costCNY(
                model: "deepseek-flash",
                promptTokens: 100,
                completionTokens: 50,
                cacheHitTokens: 20,
                date: peakDate
            ) * 2
            c.equal("today cost matches pricing", today.costCNY, expectedCost)
            c.equal("ledger trims outside day", ledger.load().count, 3)

            let single = AIUsage(promptTokens: 10, completionTokens: 5)
            c.equal("usage derives total tokens", single.totalTokens, 15)
        }
    }
}
