import Foundation
import GitKit

/// Builds a concise commit-message draft from the staged file list and diff
/// hunks. It deliberately uses deterministic local heuristics so no network
/// or model call is needed and the user can always edit the result.
public enum CommitMessageSuggester {
    public static func suggest(staged: [StatusEntry], diffs: [FileDiff]) -> String {
        guard !staged.isEmpty else { return "" }
        let entries = staged.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        // Index diffs once instead of linear-searching for every staged file.
        var diffByPath: [String: FileDiff] = [:]
        diffByPath.reserveCapacity(diffs.count * 2)
        for file in diffs {
            if diffByPath[file.path] == nil { diffByPath[file.path] = file }
            if !file.oldPath.isEmpty, diffByPath[file.oldPath] == nil {
                diffByPath[file.oldPath] = file
            }
            if !file.newPath.isEmpty, diffByPath[file.newPath] == nil {
                diffByPath[file.newPath] = file
            }
        }
        let details = entries.map { entry -> ChangeDetail in
            ChangeDetail(entry: entry, diff: diffByPath[entry.path])
        }
        if details.count == 1, let only = details.first {
            return only.singleLine
        }

        let actions = Set(details.map(\.action))
        let subject: String
        if actions.count == 1, let action = actions.first {
            subject = "\(action.title) \(details.count) 个文件"
        } else {
            subject = "更新 \(details.count) 个文件"
        }
        let body = details.map { detail in
            "- \(detail.action.title) \(detail.displayPath)"
        }.joined(separator: "\n")
        return "\(subject)\n\n\(body)"
    }

    private enum ChangeAction: Hashable {
        case added
        case modified
        case deleted
        case renamed

        var title: String {
            switch self {
            case .added: return "新增"
            case .modified: return "修改"
            case .deleted: return "删除"
            case .renamed: return "重命名"
            }
        }
    }

    private struct ChangeDetail {
        let action: ChangeAction
        let displayPath: String
        let sections: [String]
        let diff: FileDiff?

        init(entry: StatusEntry, diff: FileDiff?) {
            self.diff = diff
            displayPath = entry.displayPath
            switch entry.indexStatus {
            case "A":
                action = .added
            case "D":
                action = .deleted
            case "R", "C":
                action = .renamed
            default:
                action = .modified
            }
            let extracted = (diff?.hunks ?? [])
                .compactMap { hunk -> String? in
                    let cleaned = hunk.section
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { return nil }
                    return String(cleaned.prefix(48))
                }
            var seen = Set<String>()
            sections = extracted.filter { seen.insert($0).inserted }
        }

        var singleLine: String {
            switch action {
            case .added:
                return "新增 \(displayPath)"
            case .deleted:
                return "删除 \(displayPath)"
            case .renamed:
                return "重命名 \(displayPath)"
            case .modified:
                if isDocumentation {
                    return "更新文档 \(displayPath)"
                }
                if !sections.isEmpty {
                    let hint = sections.prefix(2).joined(separator: "、")
                    return "修改 \(displayPath)：\(hint)"
                }
                if let diff, diff.additions + diff.removals > 0 {
                    return "修改 \(displayPath)（+\(diff.additions) -\(diff.removals)）"
                }
                return "修改 \(displayPath)"
            }
        }

        private var isDocumentation: Bool {
            let ext = (displayPath as NSString).pathExtension.lowercased()
            return ["md", "markdown", "txt", "rst", "adoc"].contains(ext)
        }
    }
}

private extension FileDiff {
    var path: String {
        newPath.isEmpty ? oldPath : newPath
    }
}
