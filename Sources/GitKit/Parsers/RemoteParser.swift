import Foundation

/// Parses `git remote -v`.
///
/// Each line looks like `<name>\t<url> (fetch)` or `<name>\t<url> (push)`.
/// A remote with no explicit push URL falls back to its fetch URL (and vice
/// versa) because that is what `git push`/`git fetch` do.
public enum RemoteParser {
    public static func parse(_ data: Data) throws -> [RemoteInfo] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        var order: [String] = []
        var fetchURLs: [String: String] = [:]
        var pushURLs: [String: String] = [:]

        for rawLine in output.components(separatedBy: "\n") {
            var line = rawLine
            if line.hasSuffix("\r") { line.removeLast() }
            guard !line.isEmpty else { continue }

            guard let tab = line.firstIndex(of: "\t") else {
                throw GitError.invalidOutput(command: "remote -v", detail: "缺少制表符分隔：\(line)")
            }
            let name = String(line[..<tab])
            guard !name.isEmpty else {
                throw GitError.invalidOutput(command: "remote -v", detail: "远程名称为空：\(line)")
            }
            var remainder = String(line[line.index(after: tab)...])

            let isFetch: Bool
            if remainder.hasSuffix(" (fetch)") {
                remainder.removeLast(" (fetch)".count)
                isFetch = true
            } else if remainder.hasSuffix(" (push)") {
                remainder.removeLast(" (push)".count)
                isFetch = false
            } else {
                throw GitError.invalidOutput(command: "remote -v", detail: "无法识别 fetch/push 标记：\(line)")
            }
            let url = remainder.trimmingCharacters(in: .whitespaces)

            if fetchURLs[name] == nil && pushURLs[name] == nil {
                order.append(name)
            }
            if isFetch {
                if fetchURLs[name] == nil { fetchURLs[name] = url }
            } else {
                if pushURLs[name] == nil { pushURLs[name] = url }
            }
        }

        return order.map { name in
            let fetchURL = fetchURLs[name] ?? pushURLs[name] ?? ""
            let pushURL = pushURLs[name] ?? fetchURL
            return RemoteInfo(name: name, fetchURL: fetchURL, pushURL: pushURL)
        }
    }
}
