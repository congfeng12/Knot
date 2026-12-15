import Foundation

/// Local branch-name validation shared by creation, rename and tracking
/// branches. This rejects the cases Git itself rejects without spawning a
/// process for every keystroke; callers may additionally run
/// `git check-ref-format refs/heads/<name>` for the final word.
public enum BranchName {
    public static func validate(_ name: String) throws {
        guard !name.isEmpty else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名不能为空")
        }
        guard !name.hasPrefix("-") else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名不能以 - 开头")
        }
        guard !name.hasPrefix("/"), !name.hasSuffix("/"), !name.hasSuffix(".") else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名不能以 / 开头或以 /、. 结尾")
        }
        guard !name.contains(".."), !name.contains("//"), !name.contains("@{") else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名包含非法序列：\(name)")
        }
        let forbidden = CharacterSet(charactersIn: " ~^:?*[\\")
            .union(.controlCharacters)
        guard name.rangeOfCharacter(from: forbidden) == nil else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名包含空格或非法字符：\(name)")
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.hasSuffix(".lock") }) else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名包含 .lock 组件：\(name)")
        }
        guard !components.contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".") }) else {
            throw GitError.invalidOutput(command: "branch", detail: "分支名的路径组件不能以 . 开头或结尾：\(name)")
        }
    }

    /// Definitive Git-side check. `check-ref-format` has no `--` option, so
    /// callers must run `validate` first to reject a leading dash.
    public static func gitCheck(_ name: String, repository: GitRepository) async throws {
        try validate(name)
        _ = try await repository.output(["check-ref-format", "refs/heads/\(name)"])
    }
}
