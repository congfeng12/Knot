import Foundation
import GitKit
import PlatformKit

/// Builds the prompts sent to the configured AI provider for the four Knot
/// assistance surfaces. Prompts include only the data needed for the review and
/// keep diffs bounded so large repositories do not overflow the model context.
enum AIPromptBuilder {
    static let systemPrompt = """
    你是 Knot（macOS Git 客户端）内置的代码评审与仓库分析助手。请始终使用简体中文回答。
    只根据提供的仓库信息与 diff 进行分析，不要编造未提供的文件、行为或结论。
    输出使用简洁的 Markdown：先给一句总体结论，再用小标题和短列表说明关键点；突出重点风险与可执行的建议。
    不要执行命令，也不要复述大段原始代码。
    """

    // MARK: - Merge branch

    static func mergeBranchPrompt(
        sourceName: String,
        targetName: String,
        diff: MergeReviewDiff
    ) -> AIPrompt {
        var lines: [String] = []
        lines.append("请评审将分支 `\(sourceName)` 合并到 `\(targetName)` 的变更。")
        lines.append("")
        lines.append("## 合并信息")
        lines.append("- 来源分支：\(sourceName)")
        lines.append("- 目标分支：\(targetName)")
        lines.append("- 合并基准：\(shortOID(diff.mergeBase) ?? "无共同祖先（将直接比较两分支树）")")
        lines.append("- 来源新增提交数：\(diff.commitCount)")
        lines.append("- 变更文件数：\(diff.files.count)，新增 \(diff.additions) 行，删除 \(diff.removals) 行")
        lines.append("")
        lines.append("请重点分析：1. 合并是否引入明显冲突或兼容性风险；2. 主要改动内容；3. 需要关注的潜在问题；4. 建议的验证或测试点；5. 一句话合并说明建议（如适用于提交信息）。")
        lines.append("")
        lines.append("## 文件列表")
        lines.append(fileList(files: diff.files))
        lines.append("")
        lines.append("## 差异摘录")
        lines.append(diffExcerpt(files: diff.files))
        return AIPrompt(system: systemPrompt, user: lines.joined(separator: "\n"))
    }

    // MARK: - Merge conflict

    static func mergeConflictPrompt(
        path: String,
        operation: String,
        content: String
    ) -> AIPrompt {
        let system = """
        \(systemPrompt)
        你现在负责解决 Git 合并冲突。必须保留双方合理的业务改动，不得省略未冲突文件内容，不得留下任何冲突标记。
        只输出以下两个部分，不要输出其他前后缀：
        【解决说明】
        用 2~5 条短句说明如何合并双方改动、为何这样取舍。
        【完整文件内容】
        用一个 ``` 围栏代码块给出解决冲突后的完整文件内容。
        """
        let body = clip(content, max: 60_000)
        let user = """
        正在进行的 Git 操作：\(operation)
        冲突文件：\(path)
        下面是带冲突标记的文件内容。请解决所有冲突并返回完整文件：

        \(body)
        """
        return AIPrompt(system: system, user: user)
    }

    // MARK: - Merge preview

    static func mergePreviewPrompt(
        sourceName: String,
        targetName: String,
        diff: MergeReviewDiff,
        organized: Bool
    ) -> AIPrompt {
        var lines: [String] = []
        lines.append("请对即将进行的合并做代码评审：将 `\(sourceName)` 合并到 `\(targetName)`。")
        lines.append("")
        lines.append("## 合并信息")
        lines.append("- 来源分支：\(sourceName)")
        lines.append("- 目标分支：\(targetName)")
        lines.append("- 合并基准：\(shortOID(diff.mergeBase) ?? "无共同祖先")")
        lines.append("- 来源新增提交数：\(diff.commitCount)")
        lines.append("- 变更文件数：\(diff.files.count)，新增 \(diff.additions) 行，删除 \(diff.removals) 行")
        if organized {
            lines.append("- 差异顺序已按关联整理：新增方法/类型在前，紧随其相关修改")
        }
        lines.append("")
        lines.append("请输出：")
        lines.append("1. **总体结论**：这次合并是否适合直接合并（低/中/高风险）。")
        lines.append("2. **主要改动**：按模块或文件归纳。")
        lines.append("3. **潜在问题**：逐条列出可能的 bug、边界遗漏、回归风险或接口不兼容，并指出文件/方法名。")
        lines.append("4. **测试建议**：列出需要验证的场景。")
        lines.append("")
        lines.append("## 文件列表")
        lines.append(fileList(files: diff.files))
        lines.append("")
        lines.append("## 差异摘录")
        lines.append(diffExcerpt(files: diff.files))
        return AIPrompt(system: systemPrompt, user: lines.joined(separator: "\n"))
    }

    // MARK: - Branch detail

    static func branchDetailPrompt(
        branchName: String,
        isCurrent: Bool,
        details: BranchDetails
    ) -> AIPrompt {
        var lines: [String] = []
        lines.append("请解读分支 `\(branchName)` 的当前状态，并给出后续建议。")
        lines.append("")
        lines.append("## 分支信息")
        lines.append("- 分支名：\(branchName)")
        lines.append("- 是否为当前检出分支：\(isCurrent ? "是" : "否")")
        lines.append("- 最新提交：\(String(details.tipOID.prefix(7))) \(clip(details.tipSubject ?? "", max: 240))")
        lines.append("- 远端对应分支：\(details.upstreamName ?? "未设置")")
        if let originBranch = details.remoteOrigin?.branchName ?? details.origin.branchName {
            lines.append("- 切出分支：\(originBranch)")
        }
        if let fork = details.remoteOrigin?.commitOID ?? details.origin.commitOID {
            let subject = details.remoteOrigin?.commitSubject ?? details.origin.commitSubject ?? ""
            lines.append("- 切出提交：\(String(fork.prefix(7))) \(subject)")
        }
        if let created = details.origin.createdAt {
            lines.append("- 切出时间：\(formatDate(created))")
        }
        lines.append("- 被合并进此分支的分支：\(names(details.mergedIn))")
        lines.append("- 此分支合并到的分支：\(names(details.mergedInto))")
        if let stats = details.remoteStatistics {
            lines.append("- 远端分支统计：\(stats.commitCount) 个提交，\(stats.totalFiles) 个文件变更，新增 \(stats.addedFiles) / 修改 \(stats.modifiedFiles) / 删除 \(stats.deletedFiles)")
            if stats.linesAvailable {
                lines.append("- 远端行变更：新增 \(stats.addedLines) / 修改 \(stats.modifiedLines) / 删除 \(stats.deletedLines)")
            }
            let paths = (stats.addedFilePaths + stats.modifiedFilePaths + stats.deletedFilePaths).prefix(30)
            if !paths.isEmpty {
                lines.append("- 远端变更文件示例：\(clip(paths.joined(separator: "、"), max: 1_200))")
            }
        }
        lines.append("")
        lines.append("请用 3~5 条要点说明：这个分支目前看起来在做什么、是否落后或已合并、有哪些整洁度或合并风险，以及下一步建议（如整理提交/合并/推送）。")
        return AIPrompt(system: systemPrompt, user: lines.joined(separator: "\n"))
    }

    // MARK: - Commit detail

    static func commitDetailPrompt(
        commit: Commit,
        originBranch: String?,
        statistics: CommitStatistics?,
        files: [FileDiff]
    ) -> AIPrompt {
        var lines: [String] = []
        lines.append("请分析并总结这次提交，帮助评审者快速理解改动。")
        lines.append("")
        lines.append("## 提交信息")
        lines.append("- SHA：\(commit.oid)")
        lines.append("- 标题：\(clip(commit.subject, max: 300))")
        let body = clip(commit.body.trimmingCharacters(in: .whitespacesAndNewlines), max: 2_000)
        if !body.isEmpty {
            lines.append("- 说明：\(body)")
        }
        lines.append("- 作者：\(commit.authorName) <\(commit.authorEmail)>")
        lines.append("- 时间：\(formatDate(commit.authorDate))")
        if let originBranch, !originBranch.isEmpty {
            lines.append("- 所属分支：\(originBranch)")
        }
        if !commit.parents.isEmpty {
            lines.append("- 父提交：\(commit.parents.map { String($0.prefix(7)) }.joined(separator: "、"))")
        }
        if let statistics {
            lines.append("- 文件统计：新增 \(statistics.addedFiles) / 修改 \(statistics.modifiedFiles) / 删除 \(statistics.deletedFiles)")
            if statistics.linesAvailable {
                lines.append("- 行统计：新增 \(statistics.addedLines) / 修改 \(statistics.modifiedLines) / 删除 \(statistics.deletedLines)")
            }
            let paths = (statistics.addedFilePaths + statistics.modifiedFilePaths + statistics.deletedFilePaths).prefix(30)
            if !paths.isEmpty {
                lines.append("- 变更文件：\(clip(paths.joined(separator: "、"), max: 1_200))")
            }
        }
        if !files.isEmpty {
            lines.append("")
            lines.append("## 差异摘录")
            lines.append(diffExcerpt(files: files))
        }
        lines.append("")
        lines.append("请输出：**提交目的**（一到两句）、**主要改动**（按重要性列 2~4 条）、**风险或需要关注的地方**（如无可写“无明显风险”）。")
        return AIPrompt(system: systemPrompt, user: lines.joined(separator: "\n"))
    }

    // MARK: - Shared formatting

    static func diffExcerpt(files: [FileDiff], maxCharacters: Int = 14_000) -> String {
        guard !files.isEmpty else { return "（无文本差异）" }
        var output = ""
        var truncated = false
        let perFileLimit = 2_800
        let maxLineLength = 400

        for file in files {
            guard !truncated else { break }
            var block = "\n### \(clip(file.displayPath, max: 300))"
            if file.isNewFile { block += "（新增文件）" }
            if file.isDeletedFile { block += "（删除文件）" }
            block += "（+\(file.additions) -\(file.removals)）\n"
            if let notice = file.notice, !notice.isEmpty {
                block += "> \(clip(notice, max: 200))\n"
            }
            if file.kind == .binary {
                block += "（二进制文件，无文本 diff）\n"
                guard output.count + block.count <= maxCharacters else {
                    truncated = true
                    break
                }
                output += block
                continue
            }

            for hunk in file.hunks {
                var hunkText = "\(clip(hunk.header, max: 160)) \(clip(hunk.section, max: 160))\n"
                for line in hunk.lines {
                    let prefix: String
                    switch line.kind {
                    case .context: prefix = " "
                    case .addition: prefix = "+"
                    case .deletion: prefix = "-"
                    }
                    var content = line.text
                    if content.count > maxLineLength {
                        content = String(content.prefix(maxLineLength)) + "…"
                    }
                    let rendered = prefix + content + "\n"
                    if hunkText.count + rendered.count > perFileLimit {
                        hunkText += "…（此文件差异已截断）\n"
                        break
                    }
                    hunkText += rendered
                }
                if block.count + hunkText.count > perFileLimit {
                    block += "…（此文件差异已截断）\n"
                    break
                }
                if output.count + block.count + hunkText.count > maxCharacters {
                    truncated = true
                    break
                }
                block += hunkText
            }
            guard !truncated else { break }
            output += block
        }
        if truncated {
            output += "\n…（差异过长，其余内容已截断）\n"
        }
        return output
    }

    private static func clip(_ text: String, max: Int) -> String {
        guard max > 0, text.count > max else { return text }
        return String(text.prefix(max)) + "…"
    }

    private static func fileList(files: [FileDiff]) -> String {
        guard !files.isEmpty else { return "（无文件变更）" }
        let shown = files.prefix(80)
        var lines = shown.map { file -> String in
            let action: String
            if file.isNewFile { action = "新增" }
            else if file.isDeletedFile { action = "删除" }
            else if file.oldPath != file.newPath { action = "重命名" }
            else { action = "修改" }
            return "- [\(action)] \(clip(file.displayPath, max: 300)) (+\(file.additions) -\(file.removals))"
        }
        if files.count > shown.count {
            lines.append("- …其余 \(files.count - shown.count) 个文件未列出")
        }
        return lines.joined(separator: "\n")
    }

    private static func names(_ relations: [BranchRelation]) -> String {
        guard !relations.isEmpty else { return "无" }
        let shown = relations.prefix(20).map(\.name)
        let suffix = relations.count > shown.count ? " 等 \(relations.count) 个分支" : ""
        return shown.joined(separator: "、") + suffix
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func shortOID(_ oid: String?) -> String? {
        guard let oid, !oid.isEmpty else { return nil }
        return String(oid.prefix(7))
    }
}
