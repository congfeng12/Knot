import Foundation
import GitKit

public struct ReleaseVersionRuleAnalysisResult: Sendable, Equatable {
    public let rules: [ReleaseVersionFileRule]
    public let analyzedFiles: [String]
    public let skippedFiles: [String]

    public init(
        rules: [ReleaseVersionFileRule],
        analyzedFiles: [String],
        skippedFiles: [String]
    ) {
        self.rules = rules
        self.analyzedFiles = analyzedFiles
        self.skippedFiles = skippedFiles
    }
}

/// 自动分析 GitOps 仓库中同一应用在各环境目录下的版本文件，
/// 为 Kustomize `newTag` / YAML 版本字段 / 正则规则生成版本号规则。
public enum GitOpsVersionRuleAnalyzer {
    public static func analyze(
        selectedFileURL: URL,
        searchRootURL: URL? = nil
    ) -> ReleaseVersionRuleAnalysisResult {
        let selectedURL = selectedFileURL.standardizedFileURL
        let fileName = selectedURL.lastPathComponent
        let appDirectoryName = selectedURL.deletingLastPathComponent().lastPathComponent
        let root = (searchRootURL ?? discoverRepositoryRoot(from: selectedURL))
            .standardizedFileURL
        guard !fileName.isEmpty, !appDirectoryName.isEmpty else {
            return ReleaseVersionRuleAnalysisResult(rules: [], analyzedFiles: [], skippedFiles: [selectedURL.path])
        }

        var files = collectMatchingFiles(
            root: root,
            appDirectoryName: appDirectoryName,
            fileName: fileName
        )
        if !files.contains(where: { $0.path == selectedURL.path }) {
            files.append(selectedURL)
        }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var generatedRules: [ReleaseVersionFileRule] = []
        var analyzed: [String] = []
        var skipped: [String] = []
        for fileURL in files {
            guard let data = try? Data(contentsOf: fileURL),
                  data.count <= 2 * 1024 * 1024,
                  let content = String(data: data, encoding: .utf8) else {
                skipped.append(fileURL.path)
                continue
            }
            let fileRules = generateRules(
                forFileURL: fileURL,
                content: content,
                root: root,
                appDirectoryName: appDirectoryName
            )
            if fileRules.isEmpty {
                skipped.append(fileURL.path)
            } else {
                generatedRules.append(contentsOf: fileRules)
                analyzed.append(fileURL.path)
            }
        }
        return ReleaseVersionRuleAnalysisResult(
            rules: generatedRules,
            analyzedFiles: analyzed,
            skippedFiles: skipped
        )
    }

    /// 解析单个文件内容生成规则（供自动分析与自测使用）。
    public static func generateRules(
        forFileURL fileURL: URL,
        content: String,
        root: URL,
        appDirectoryName: String
    ) -> [ReleaseVersionFileRule] {
        let envLabel = environmentLabel(
            for: fileURL,
            root: root,
            appDirectoryName: appDirectoryName
        )
        let ns = content as NSString
        var entries: [(valueRange: NSRange, imageName: String?)] = []
        var currentImage: String?
        var index = 0
        while index < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: index, length: 0))
            var line = ns.substring(with: lineRange)
            if line.hasSuffix("\n") { line.removeLast() }
            if line.hasSuffix("\r") { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- name:") {
                currentImage = trimmed.dropFirst("- name:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !trimmed.hasPrefix("#"),
               let regex = try? NSRegularExpression(
                   pattern: #"^[ \t]*newTag[ \t]*:[ \t]*["']?([^\s"'#]+)"#,
                   options: []
               ),
               let match = regex.firstMatch(
                   in: line,
                   range: NSRange(location: 0, length: (line as NSString).length)
               ),
               match.numberOfRanges > 1 {
                let valueRange = NSRange(
                    location: lineRange.location + match.range(at: 1).location,
                    length: match.range(at: 1).length
                )
                if valueRange.location != NSNotFound, valueRange.length > 0 {
                    entries.append((valueRange, currentImage))
                }
            }
            let next = NSMaxRange(lineRange)
            if next <= index { break }
            index = next
        }

        if entries.count == 1 {
            return [
                ReleaseVersionFileRule(
                    filePath: fileURL.path,
                    kind: .yaml,
                    fieldOrPattern: "newTag",
                    displayName: envLabel
                )
            ]
        }
        if entries.count > 1 {
            var rules: [ReleaseVersionFileRule] = []
            for (offset, entry) in entries.enumerated() {
                guard let pattern = try? VersionRulePatternGenerator.pattern(
                    in: content,
                    selectedRange: entry.valueRange
                ) else { continue }
                let imageSuffix = entry.imageName.flatMap { name -> String? in
                    let leaf = name.split(separator: "/").last.map(String.init) ?? name
                    return leaf.isEmpty ? nil : leaf
                } ?? L10nFallback.newTag(offset + 1)
                let name = envLabel.isEmpty ? imageSuffix : "\(envLabel) · \(imageSuffix)"
                rules.append(
                    ReleaseVersionFileRule(
                        filePath: fileURL.path,
                        kind: .regex,
                        fieldOrPattern: pattern,
                        displayName: name
                    )
                )
            }
            if !rules.isEmpty { return rules }
        }

        guard let detected = ReleaseVersionFileRule.detectedConfiguration(
            filePath: fileURL.path,
            content: content
        ) else { return [] }
        return [
            ReleaseVersionFileRule(
                filePath: fileURL.path,
                kind: detected.kind,
                fieldOrPattern: detected.fieldOrPattern,
                displayName: envLabel
            )
        ]
    }

    private enum L10nFallback {
        static func newTag(_ index: Int) -> String {
            "newTag \(index)"
        }
    }

    private static func environmentLabel(
        for fileURL: URL,
        root: URL,
        appDirectoryName: String
    ) -> String {
        let parent = fileURL.deletingLastPathComponent().standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        let relative: String
        if parent.hasPrefix(rootPath + "/") {
            relative = String(parent.dropFirst(rootPath.count + 1))
        } else {
            relative = fileURL.deletingLastPathComponent().lastPathComponent
        }
        var components = relative.split(separator: "/").map(String.init)
        if components.last == appDirectoryName {
            components.removeLast()
        }
        return components.joined(separator: "/")
    }

    private static func discoverRepositoryRoot(from fileURL: URL) -> URL {
        var directory = fileURL.deletingLastPathComponent().standardizedFileURL
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
                return directory
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return fileURL.deletingLastPathComponent().standardizedFileURL
    }

    private static func collectMatchingFiles(
        root: URL,
        appDirectoryName: String,
        fileName: String
    ) -> [URL] {
        let fileManager = FileManager.default
        let rootPath = root.standardizedFileURL.path
        var results: [URL] = []
        let skippedDirectories: Set<String> = [
            ".git", ".hg", ".svn", "node_modules", "Pods", ".build", "build",
            ".openidea", "DerivedData",
        ]
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return results }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                if skippedDirectories.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }
                let relative = url.standardizedFileURL.path.replacingOccurrences(of: rootPath, with: "")
                let depth = relative.split(separator: "/").count
                if depth > 8 {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true,
                  name == fileName,
                  url.deletingLastPathComponent().lastPathComponent == appDirectoryName else {
                continue
            }
            results.append(url.standardizedFileURL)
        }
        return results
    }
}
