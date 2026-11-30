import Foundation

/// Builds the prompt used by the "AI 生成提交信息" feature.
///
/// Everything here is pure string processing — the provider/network layer lives
/// elsewhere. The prompt asks the model for a small, machine-readable JSON
/// object (`type` / `subject` / `body`) and includes recent commit subjects so
/// the generated message matches the repository's own style.
public struct CommitMessagePrompt {
    /// Builds the full prompt for a diff.
    ///
    /// - Parameters:
    ///   - diff: Unified diff of the staged changes.
    ///   - recentSubjects: Recent commit subjects, newest first, used as style reference.
    ///   - maxCharacters: Maximum number of diff characters sent to the model.
    public static func build(
        diff: String,
        recentSubjects: [String] = [],
        maxCharacters: Int = 6000
    ) -> String {
        let clippedDiff = truncateDiff(diff, maxCharacters: maxCharacters)
        let recent = recentSubjects
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(10)
            .map { "- \($0)" }

        var sections: [String] = []

        sections.append(
            """
            你是一位资深 Git 提交信息助手。请根据下面的代码改动（diff）生成一条准确、简洁的中文提交信息。

            输出要求：
            1. 只输出一个合法的 JSON 对象，不要输出 Markdown 代码块、注释或任何额外解释。
            2. JSON 对象必须包含且只包含以下三个字段：
               - "type"：变更类型，只能取 feat、fix、refactor、perf、docs、test、chore、style、build、ci 之一。
               - "subject"：一句话摘要，不超过 72 个字符，使用祈使语气，不要以句号结尾，不要包含 type 前缀。
               - "body"：详细说明，可为空字符串；描述变更的动机、实现方式与影响，必要时分点说明。
            3. 全部内容使用中文；专有名词、代码标识符、文件路径保持原文。
            4. 只依据 diff 中出现的改动，不要编造未发生的变化。
            """
        )

        if !recent.isEmpty {
            sections.append(
                "最近提交风格（供参考，不要照抄）：\n" + recent.joined(separator: "\n")
            )
        }

        sections.append(
            "代码改动（diff，可能已截断）：\n<diff>\n" + clippedDiff + "\n</diff>"
        )

        return sections.joined(separator: "\n\n")
    }

    /// Truncates a diff by whole lines to at most `maxCharacters` characters and
    /// appends a `… (truncated)` marker.
    public static func truncateDiff(_ diff: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0 else { return "" }
        guard diff.count > maxCharacters else { return diff }

        let marker = "\n… (truncated)"
        guard maxCharacters > marker.count else {
            return String(marker.prefix(maxCharacters))
        }

        let budget = maxCharacters - marker.count
        var cut = diff.prefix(budget)
        // Prefer a line boundary so the model never sees half a diff line.
        if let lastNewline = cut.lastIndex(of: "\n"), lastNewline > cut.startIndex {
            cut = cut[..<lastNewline]
        }
        return String(cut) + marker
    }

    /// Trims arbitrary text to a character budget (approximating a token budget)
    /// at a line boundary, marking the cut with an ellipsis.
    public static func trimToTokenBudget(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0 else { return "" }
        guard text.count > maxCharacters else { return text }

        let ellipsis = "…"
        let budget = max(maxCharacters - ellipsis.count, 0)
        var cut = text.prefix(budget)
        if let lastNewline = cut.lastIndex(of: "\n"), lastNewline > cut.startIndex {
            cut = cut[..<lastNewline]
        }
        return String(cut) + ellipsis
    }
}
