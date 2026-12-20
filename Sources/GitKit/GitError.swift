import Foundation

/// Errors surfaced by the Git engine.
public enum GitError: Error, LocalizedError, Sendable, Equatable {
    case executableNotFound(searched: [String])
    case notARepository(path: String)
    case commandFailed(arguments: [String], exitCode: Int32, message: String)
    case timedOut(arguments: [String], seconds: TimeInterval)
    case cancelled(arguments: [String])
    case invalidOutput(command: String, detail: String)
    case io(String)
    case protectedBranch(name: String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let paths):
            return "找不到 Git 可执行文件（已检查：\(paths.joined(separator: ", "))）。请安装 Xcode Command Line Tools：xcode-select --install"
        case .notARepository(let path):
            return "\(path) 不是一个 Git 仓库"
        case .commandFailed(let arguments, let exitCode, let message):
            let command = SecretRedactor.redact((["git"] + arguments).joined(separator: " "))
            let trimmed = SecretRedactor.redact(
                message.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if let explanation = GitError.mergeFailureExplanation(
                arguments: arguments,
                exitCode: exitCode,
                command: command,
                output: trimmed
            ) {
                return explanation
            }
            return "git 命令失败（退出码 \(exitCode)）：\(command)\n\(trimmed)"
        case .timedOut(let arguments, let seconds):
            let command = SecretRedactor.redact((["git"] + arguments).joined(separator: " "))
            let secondsText: String
            if seconds.isFinite {
                secondsText = String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), max(seconds, 0))
            } else {
                secondsText = "∞"
            }
            return "git 操作超时（\(secondsText)s）：\(command)"
        case .cancelled:
            return "git 操作已取消"
        case .invalidOutput(let command, let detail):
            return "无法解析 git 输出（\(command)）：\(detail)"
        case .io(let message):
            return "IO 错误：\(message)"
        case .protectedBranch(let name):
            return "主分支受保护，不能删除：\(name)"
        }
    }

    /// Git uses exit code 1 for conflicts and other expected merge refusals
    /// (dirty worktree, unrelated histories, invalid source). Translate that
    /// into an actionable message while preserving Git's own diagnostics.
    private static func mergeFailureExplanation(
        arguments: [String],
        exitCode: Int32,
        command: String,
        output: String
    ) -> String? {
        guard exitCode == 1,
              let subcommand = arguments.first,
              subcommand == "merge" else { return nil }

        let conflictPaths = mergeConflictPaths(in: output)
        let lowercased = output.lowercased()
        var lines: [String] = []

        if !conflictPaths.isEmpty || lowercased.contains("conflict") || output.contains("冲突") {
            lines.append("合并失败（退出码 1）：存在合并冲突，Git 无法自动完成本次合并。")
            if !conflictPaths.isEmpty {
                lines.append("冲突文件：" + conflictPaths.joined(separator: "、"))
            }
            lines.append("请解决冲突并提交；如果不想继续，请中止本次合并。")
        } else if lowercased.contains("overwritten by merge")
                    || lowercased.contains("local changes") {
            lines.append("合并失败（退出码 1）：当前分支有未提交改动，合并会覆盖这些改动。")
            lines.append("请先提交或暂存/清理本地改动后再合并。")
        } else if lowercased.contains("unrelated histories") {
            lines.append("合并失败（退出码 1）：两个分支没有共同提交历史，Git 拒绝自动合并。")
            lines.append("请确认分支是否正确，必要时使用 --allow-unrelated-histories。")
        } else if lowercased.contains("not something we can merge") {
            lines.append("合并失败（退出码 1）：要合并的来源分支不存在或不是有效提交。")
            lines.append("请检查分支名称或重新拉取远端分支后再试。")
        } else {
            lines.append("合并失败（退出码 1）：Git 无法自动完成合并，常见原因是存在冲突、工作区有未提交改动，或分支历史不相关。")
            lines.append("请查看下方 Git 输出确认具体原因。")
        }
        if !output.isEmpty {
            lines.append("")
            lines.append(output)
        }
        lines.append("")
        lines.append("命令：\(command)")
        return lines.joined(separator: "\n")
    }

    /// Extracts paths from Git conflict lines such as
    /// `CONFLICT (content): Merge conflict in Sources/App.swift`.
    private static func mergeConflictPaths(in output: String) -> [String] {
        var paths: [String] = []
        var seen = Set<String>()
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("CONFLICT"), let range = line.range(of: "Merge conflict in ") else {
                continue
            }
            let path = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty, seen.insert(path).inserted else { continue }
            paths.append(path)
        }
        return paths
    }
}
