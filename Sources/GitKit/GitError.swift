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
            return "git 命令失败（退出码 \(exitCode)）：\(command)\n\(trimmed)"
        case .timedOut(let arguments, let seconds):
            let command = SecretRedactor.redact((["git"] + arguments).joined(separator: " "))
            return "git 操作超时（\(Int(seconds))s）：\(command)"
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
}
