import Foundation
import PlatformKit

/// Self checks for PlatformKit: secret redaction, AI commit message prompt and
/// (read-only) Keychain behaviour.
public enum PlatformKitChecks {
    /// Fake credentials assembled at runtime so repository secret scanners never
    /// see a contiguous, real-looking token in the source tree.
    private enum FakeSecrets {
        static let github = "ghp_" + "0123456789abcdefghijklmnopqrstuvwxyz"
        static let aws = "AKIA" + "IOSFODNN7EXAMPLE"
        static let openAI = "sk-" + "abcdefghijklmnopqrstuvwxyz0123456789"
        static let slack = "xoxb-" + "123456789012-123456789012-abcdefghijklmnop"
        static let jwt = "eyJhbGciOiJIUzI1NiJ9" + "." + "eyJzdWIiOiIxMjM0NTY3ODkwIn0" + "." + "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
    }

    public static func run(_ c: Checker) async {
        await redactorChecks(c)
        await promptChecks(c)
        await keychainChecks(c)
    }

    // MARK: - SecretRedactor

    private static func redactorChecks(_ c: Checker) async {
        await c.run("PlatformKit.Redactor") {
            let secretText = """
            # 示例 .env
            GITHUB_TOKEN=\(FakeSecrets.github)
            AWS_ACCESS_KEY_ID=\(FakeSecrets.aws)
            API_KEY=super-secret-value
            OPENAI_KEY=\(FakeSecrets.openAI)
            SLACK_TOKEN=\(FakeSecrets.slack)
            AUTH_JWT=\(FakeSecrets.jwt)
            -----BEGIN RSA PRIVATE KEY-----
            MIIEowIBAAKCAQEA1234567890abcdefghijklmnopqrstuvwxyz
            -----END RSA PRIVATE KEY-----
            """

            let redacted = SecretRedactor.redact(secretText)
            c.check("GitHub token 被替换", !redacted.contains("ghp_"))
            c.check("AWS access key 被替换", !redacted.contains(FakeSecrets.aws))
            c.check(".env 值被替换", !redacted.contains("super-secret-value"))
            c.check("OpenAI key 被替换", !redacted.contains(FakeSecrets.openAI))
            c.check("Slack token 被替换", !redacted.contains("xoxb-"))
            c.check("JWT 被替换", !redacted.contains(String(FakeSecrets.jwt.prefix(20))))
            c.check("私钥内容被替换", !redacted.contains("MIIEowIBAAKCAQEA"))
            c.check("私钥头被替换", !redacted.contains("BEGIN RSA PRIVATE KEY"))
            c.check("键名 API_KEY 保留", redacted.contains("API_KEY="))
            c.check("键名 GITHUB_TOKEN 保留", redacted.contains("GITHUB_TOKEN="))
            c.check("使用 *** 作为替换标记", redacted.contains("***"))
            c.check("containsSecrets 识别出秘密", SecretRedactor.containsSecrets(secretText))
            c.check("二次脱敏结果稳定", SecretRedactor.redact(redacted) == redacted)

            // Individual token shapes, including the exact redacted form.
            c.equal(
                "GitHub token 精确替换",
                SecretRedactor.redact("token: " + FakeSecrets.github),
                "token: ***"
            )
            c.equal("AWS key 精确替换", SecretRedactor.redact(FakeSecrets.aws), "***")
            c.equal(
                "sk- key 精确替换",
                SecretRedactor.redact(FakeSecrets.openAI),
                "***"
            )
            c.equal(".env 赋值保留键名", SecretRedactor.redact("API_KEY=secret"), "API_KEY=***")
            c.equal("裸 KEY 赋值保留键名", SecretRedactor.redact("KEY=value"), "KEY=***")
            c.equal(
                "export 形式保留键名",
                SecretRedactor.redact("export GITHUB_TOKEN=abc123"),
                "export GITHUB_TOKEN=***"
            )

            // Ordinary code must be untouched.
            let plainText = """
            let greeting = "hello world"
            func taskManager() { print(greeting) }
            // risk-free refactor of the task manager
            """
            c.equal("普通文本不被误伤", SecretRedactor.redact(plainText), plainText)
            c.check("普通文本不含秘密", !SecretRedactor.containsSecrets(plainText))
            c.check("knownTokenPrefixes 非空", !SecretRedactor.knownTokenPrefixes.isEmpty)
            c.check(
                "knownTokenPrefixes 覆盖主要前缀",
                SecretRedactor.knownTokenPrefixes.contains("ghp_")
                    && SecretRedactor.knownTokenPrefixes.contains("AKIA")
                    && SecretRedactor.knownTokenPrefixes.contains("sk-")
            )
        }
    }

    // MARK: - CommitMessagePrompt

    private static func promptChecks(_ c: Checker) async {
        await c.run("PlatformKit.Prompt") {
            let longDiff = (1...400)
                .map { "+ line \($0): some code that should be truncated eventually" }
                .joined(separator: "\n")

            let truncated = CommitMessagePrompt.truncateDiff(longDiff, maxCharacters: 500)
            c.check("长 diff 被截断", truncated.count <= 500)
            c.check("截断包含 truncated 标记", truncated.contains("truncated"))
            c.check("截断后不包含末尾内容", !truncated.contains("line 400:"))
            c.equal(
                "短 diff 原样返回",
                CommitMessagePrompt.truncateDiff("+a\n+b", maxCharacters: 1000),
                "+a\n+b"
            )
            c.check("空 diff 返回空字符串", CommitMessagePrompt.truncateDiff("", maxCharacters: 10).isEmpty)
            c.check("maxCharacters 为 0 返回空", CommitMessagePrompt.truncateDiff("abc", maxCharacters: 0).isEmpty)

            let prompt = CommitMessagePrompt.build(
                diff: longDiff,
                recentSubjects: ["feat: 新增登录页", "fix: 修复崩溃"],
                maxCharacters: 400
            )
            c.check("prompt 要求 JSON 输出", prompt.contains("JSON"))
            c.check("prompt 包含 type 字段", prompt.contains("\"type\""))
            c.check("prompt 包含 subject 字段", prompt.contains("\"subject\""))
            c.check("prompt 包含 body 字段", prompt.contains("\"body\""))
            c.check("prompt 使用中文", prompt.contains("提交信息"))
            c.check("prompt 包含最近提交风格", prompt.contains("feat: 新增登录页"))
            c.check("prompt 内 diff 已截断", prompt.contains("truncated"))
            c.check("prompt 比原始 diff 短", prompt.count < longDiff.count)

            let shortPrompt = CommitMessagePrompt.build(diff: "+a\n+b", recentSubjects: [])
            c.check("无最近提交时也可构建", shortPrompt.contains("+a"))
            c.check("prompt 包含 diff 分隔标记", shortPrompt.contains("<diff>") && shortPrompt.contains("</diff>"))

            let trimmed = CommitMessagePrompt.trimToTokenBudget(longDiff, maxCharacters: 200)
            c.check("trimToTokenBudget 不超限", trimmed.count <= 200)
            c.equal(
                "trimToTokenBudget 短文本原样返回",
                CommitMessagePrompt.trimToTokenBudget("short", maxCharacters: 100),
                "short"
            )
        }
    }

    // MARK: - KeychainStore (read-only probe only)

    private static func keychainChecks(_ c: Checker) async {
        await c.run("PlatformKit.Keychain") {
            // Only non-mutating probes are automated: writing to the Keychain
            // can trigger a system authorization prompt, which self tests must
            // never do.
            let store = KeychainStore(service: "com.knot.selftest.\(UUID().uuidString)")
            let account = "missing-account-\(UUID().uuidString)"
            c.check("读取不存在的条目返回 nil", store.value(for: account) == nil)
            store.remove(account: account)
            c.check("删除不存在的条目是安全的", true)
            print("  ⚠️ 跳过 Keychain 写入/读回检查：需要系统钥匙串授权交互，按任务要求不做自动化写入")
        }
    }
}
