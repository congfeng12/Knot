import Foundation

/// Best-effort secret redaction for text that leaves the app (AI prompts, logs,
/// diagnostics).
///
/// The patterns cover the credential shapes a git client is most likely to
/// encounter — GitHub / AWS / OpenAI / Slack tokens, JWTs, PEM private keys and
/// `.env` style assignments — while keeping false positives low enough that
/// ordinary source code is left untouched. Redaction is idempotent: running it
/// twice produces the same output.
public struct SecretRedactor {
    /// Human readable list of the credential prefixes this redactor recognises.
    public static let knownTokenPrefixes: [String] = [
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",
        "AKIA",
        "sk-",
        "oc_sk_",
        "xoxb-", "xoxp-",
        "eyJ",
        "-----BEGIN",
    ]

    /// Replacement for a detected secret.
    private static let replacement = "***"

    /// Complete PEM private key block (header through footer).
    private static let privateKeyBlock = regex(
        #"-----BEGIN[A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END[A-Z0-9 ]*PRIVATE KEY-----"#
    )

    /// Unterminated PEM private key: redact the header and everything after it
    /// rather than risk leaking the key body.
    private static let privateKeyOrphan = regex(
        #"-----BEGIN[A-Z0-9 ]*PRIVATE KEY-----[\s\S]*"#
    )

    /// Individual token shapes. Lookbehinds avoid matching inside longer words
    /// (e.g. `risk-...` for `sk-`).
    private static let tokenPatterns: [NSRegularExpression] = [
        regex(#"(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}"#),
        regex(#"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"#),
        regex(#"\bAKIA[0-9A-Z]{16}\b"#),
        regex(#"(?<![A-Za-z0-9_])oc_sk_[A-Za-z0-9_-]{20,}"#),
        regex(#"(?<![A-Za-z0-9_])sk-[A-Za-z0-9_-]{20,}"#),
        regex(#"\bxox[bp]-[A-Za-z0-9-]{10,}"#),
        regex(#"eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}"#),
    ]

    /// Credentials embedded in an HTTP(S) URL: `https://user:token@host/repo`.
    /// The scheme is kept so the redacted text still reads like a URL.
    private static let urlUserInfo = regex(
        #"(https?://)[^/\s:@]+:[^/\s@]+@"#
    )

    /// Secret query/fragment parameters embedded in URLs, e.g.
    /// `https://host/repo?access_token=abc` or `?token=...&x=1`.
    private static let urlQuerySecret = regex(
        #"([?&#](?:access_token|token|private_token|auth|api_key|apikey|key|password|secret|signature|sig)=)[^&#\s"'<>]+"#,
        options: [.caseInsensitive]
    )

    /// `.env` / shell style assignment: keep the key, redact the value.
    /// Anchored to the start of a line so ordinary expressions such as
    /// `let password = ...` are not touched.
    private static let envAssignment = regex(
        #"^((?:export[ \t]+)?(?:[A-Za-z_][A-Za-z0-9_]*)?(?:KEY|TOKEN|SECRET|PASSWORD)[A-Za-z0-9_]*[ \t]*=[ \t]*)(.+)$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )

    /// Replaces every recognised secret in `text` with `***`.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty, mightContainSecret(text) else { return text }
        var result = text

        result = replaceMatches(of: privateKeyBlock, in: result)
        result = replaceMatches(of: privateKeyOrphan, in: result)
        result = replaceMatches(of: urlUserInfo, in: result, template: "$1***@")
        result = replaceMatches(of: urlQuerySecret, in: result, template: "$1" + replacement)
        for pattern in tokenPatterns {
            result = replaceMatches(of: pattern, in: result)
        }
        // Env assignments are redacted last so token-shaped values have already
        // been collapsed; the template keeps group 1 (the key and `=`).
        result = envAssignment.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1" + replacement
        )
        return result
    }

    /// Cheap prefilter so ordinary git command lines and source snippets do
    /// not pay for nine regex passes on every log message.
    private static func mightContainSecret(_ text: String) -> Bool {
        if text.contains("-----BEGIN") || text.contains("eyJ") || text.contains("AKIA") {
            return true
        }
        if text.contains("://"), text.contains("@") { return true }
        for prefix in ["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "sk-", "oc_sk_", "xoxb-", "xoxp-"] {
            if text.contains(prefix) { return true }
        }
        if text.contains("=") {
            let lower = text.lowercased()
            if lower.contains("key") || lower.contains("token") || lower.contains("secret") || lower.contains("password") {
                return true
            }
        }
        return false
    }

    /// Returns `true` when `text` contains anything `redact` would replace.
    public static func containsSecrets(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        if privateKeyBlock.firstMatch(in: text, range: range) != nil { return true }
        if privateKeyOrphan.firstMatch(in: text, range: range) != nil { return true }
        if urlUserInfo.firstMatch(in: text, range: range) != nil { return true }
        if urlQuerySecret.firstMatch(in: text, range: range) != nil { return true }
        if tokenPatterns.contains(where: { $0.firstMatch(in: text, range: range) != nil }) { return true }
        return envAssignment.firstMatch(in: text, range: range) != nil
    }

    // MARK: - Internals

    private static func replaceMatches(
        of regex: NSRegularExpression,
        in text: String,
        template: String = replacement
    ) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }

    private static func regex(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        if let compiled = try? NSRegularExpression(pattern: pattern, options: options) {
            return compiled
        }
        // A malformed built-in pattern is a programming error; use an empty
        // expression (matches nothing) instead of crashing the app.
        return NSRegularExpression()
    }
}
