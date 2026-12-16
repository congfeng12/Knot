import Foundation

/// One contributor aggregated from `git shortlog`.
public struct RepositoryContributor: Sendable, Hashable, Identifiable {
    public let name: String
    public let email: String
    public let commitCount: Int

    public init(name: String, email: String = "", commitCount: Int) {
        self.name = name
        self.email = email
        self.commitCount = commitCount
    }

    public var id: String { email.isEmpty ? name : email.lowercased() }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? email : trimmed
    }
}

/// One detected language and the number of tracked blob bytes it owns.
public struct RepositoryLanguage: Sendable, Hashable, Identifiable {
    public let name: String
    public let bytes: Int

    public init(name: String, bytes: Int) {
        self.name = name
        self.bytes = max(0, bytes)
    }

    public var id: String { name }
}

/// Repository overview shown by the project-details overlay.
public struct RepositorySummary: Sendable, Hashable {
    public let contributors: [RepositoryContributor]
    public let languages: [RepositoryLanguage]
    public let totalLanguageBytes: Int

    public init(
        contributors: [RepositoryContributor],
        languages: [RepositoryLanguage],
        totalLanguageBytes: Int = 0
    ) {
        self.contributors = contributors
        self.languages = languages
        self.totalLanguageBytes = max(0, totalLanguageBytes)
    }

    public static let empty = RepositorySummary(contributors: [], languages: [])
}

/// Parsed remote URL in a host/path form usable for web and API lookups.
public struct RemoteRepositoryLocation: Sendable, Hashable {
    public let host: String
    /// Repository path without a leading slash or trailing `.git`.
    public let path: String
    /// Original remote scheme (`http`, `https`, `ssh`, `git`).
    public let scheme: String
    /// Explicit port for http/https remotes; nil when the remote did not
    /// specify one or used a transport other than http/https.
    public let port: Int?

    public init?(remoteURL: String) {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let components = URLComponents(string: trimmed),
           let scheme = components.scheme?.lowercased(),
           ["http", "https", "ssh", "git"].contains(scheme),
           let host = components.host,
           !host.isEmpty {
            let cleaned = Self.cleanPath(components.path)
            guard !cleaned.isEmpty else { return nil }
            self.host = host
            self.path = cleaned
            self.scheme = scheme
            self.port = (scheme == "http" || scheme == "https") ? components.port : nil
            return
        }

        // SCP-like syntax: `git@host:owner/repo.git`.
        guard let colon = trimmed.firstIndex(of: ":"),
              !trimmed[..<colon].contains("/") else {
            return nil
        }
        let hostPart = String(trimmed[..<colon])
        let host = hostPart.split(separator: "@").last.map(String.init) ?? hostPart
        let cleaned = Self.cleanPath(String(trimmed[trimmed.index(after: colon)...]))
        guard !host.isEmpty, !cleaned.isEmpty else { return nil }
        self.host = host
        self.path = cleaned
        self.scheme = "ssh"
        self.port = nil
    }

    public var webURL: URL? {
        var components = URLComponents()
        components.scheme = scheme == "http" ? "http" : "https"
        components.host = host
        components.port = port
        components.path = "/" + path
        return components.url
    }

    public var displayName: String {
        if let port {
            return "\(host):\(port)/\(path)"
        }
        return "\(host)/\(path)"
    }

    private static func cleanPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix(".git") {
            path.removeLast(4)
        }
        return path
    }
}

public extension GitRepository {
    /// Aggregates contributors, language bytes and other overview data without
    /// touching the working tree or refs. Git failures are propagated so the
    /// UI can distinguish an empty repository from a broken query.
    func repositorySummary() async throws -> RepositorySummary {
        let head = try await run(["rev-parse", "--verify", "HEAD"])
        guard head.exitCode == 0 else {
            // Unborn HEAD: a valid repository with no commits yet.
            return .empty
        }
        async let contributors = contributorSummary()
        async let languages = languageBreakdown()
        let (authors, languageResult) = try await (contributors, languages)
        return RepositorySummary(
            contributors: authors,
            languages: languageResult.languages,
            totalLanguageBytes: languageResult.totalBytes
        )
    }

    /// Authors across the current HEAD history, newest counts first.
    func contributorSummary() async throws -> [RepositoryContributor] {
        let arguments = [
            "-c", "i18n.logOutputEncoding=UTF-8",
            "shortlog", "-sne", "--no-color", "HEAD"
        ]
        let result = try await run(arguments)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }

        var byIdentity: [String: RepositoryContributor] = [:]
        for rawLine in result.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let split = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            guard let count = Int(line[..<split]) else { continue }
            let identity = line[split...].trimmingCharacters(in: .whitespaces)
            guard !identity.isEmpty else { continue }

            var name = identity
            var email = ""
            if let open = identity.lastIndex(of: "<"),
               let close = identity.lastIndex(of: ">"),
               open < close {
                email = String(identity[identity.index(after: open)..<close])
                    .trimmingCharacters(in: .whitespaces)
                name = String(identity[..<open]).trimmingCharacters(in: .whitespaces)
            }
            if name.isEmpty { name = email }
            let key = email.isEmpty ? name.lowercased() : email.lowercased()
            if let existing = byIdentity[key] {
                byIdentity[key] = RepositoryContributor(
                    name: existing.name,
                    email: existing.email.isEmpty ? email : existing.email,
                    commitCount: existing.commitCount + count
                )
            } else {
                byIdentity[key] = RepositoryContributor(
                    name: name,
                    email: email,
                    commitCount: count
                )
            }
        }

        return byIdentity.values.sorted { lhs, rhs in
            if lhs.commitCount != rhs.commitCount { return lhs.commitCount > rhs.commitCount }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    /// Language share by tracked blob size at HEAD, following GitHub-style
    /// Linguist rules: binary, documentation, configuration/data and vendored
    /// files are excluded so prose like Markdown or `.strings`/`.plist` does
    /// not dilute the code percentages.
    func languageBreakdown() async throws -> (languages: [RepositoryLanguage], totalBytes: Int) {
        let arguments = ["ls-tree", "-r", "-l", "-z", "HEAD"]
        let result = try await run(arguments)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }

        var bytesByLanguage: [String: Int] = [:]
        for record in result.stdout.split(separator: UInt8(0)) {
            let line = String(decoding: record, as: UTF8.self)
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let metadata = line[..<tab].split(separator: " ", omittingEmptySubsequences: true)
            guard metadata.count >= 4,
                  metadata[1] == "blob",
                  metadata[0] == "100644" || metadata[0] == "100755",
                  let size = Int(metadata[3]) else { continue }
            let path = String(line[line.index(after: tab)...])
            guard !Self.isExcludedFromLanguageStats(path),
                  let language = Self.languageName(forPath: path) else { continue }
            bytesByLanguage[language, default: 0] += size
        }

        let languages = bytesByLanguage
            .map { RepositoryLanguage(name: $0.key, bytes: $0.value) }
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        let total = languages.reduce(0) { $0 + $1.bytes }
        return (languages, total)
    }

    /// Mirrors GitHub Linguist's default exclusions closely enough for an
    /// accurate overview: documentation/CI metadata paths, vendored/generated
    /// trees and lock files are not part of the language percentage.
    static func isExcludedFromLanguageStats(_ path: String) -> Bool {
        let components = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.lowercased() }
        guard !components.isEmpty else { return true }
        let ignoredDirectories: Set<String> = [
            "docs", "doc", "documentation", ".github",
            ".build", "build", "deriveddata",
            "node_modules", "pods", "carthage", "vendor", "vendors",
            "third_party", "third-party", "external", "deps", "dist",
        ]
        if components.contains(where: { ignoredDirectories.contains($0) }) {
            return true
        }
        let base = components.last ?? ""
        if components.count == 1 {
            let documentationPrefixes = [
                "readme", "changelog", "changes", "license", "licence",
                "copying", "contributing", "code_of_conduct", "security",
                "support", "authors", "notice", "patents",
            ]
            if documentationPrefixes.contains(where: { base == $0 || base.hasPrefix($0 + ".") }) {
                return true
            }
        }
        let lockFiles: Set<String> = [
            "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
            "podfile.lock", "cartfile.resolved", "package.resolved",
            "composer.lock", "gemfile.lock",
        ]
        if lockFiles.contains(base) { return true }
        if base.hasSuffix(".min.js") || base.hasSuffix(".min.css") || base.hasSuffix(".map") {
            return true
        }
        if base.contains(".generated.") || base.hasSuffix(".pb.go") {
            return true
        }
        return false
    }

    static func languageName(forPath path: String) -> String? {
        let fileName = (path as NSString).lastPathComponent.lowercased()
        switch fileName {
        case "dockerfile": return "Dockerfile"
        case "makefile", "gnumakefile": return "Makefile"
        case "cmakelists.txt": return "CMake"
        case "gemfile", "rakefile", "podfile": return "Ruby"
        case "jenkinsfile": return "Groovy"
        default: break
        }

        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "Swift"
        case "m", "mm": return "Objective-C"
        case "c", "h": return "C"
        case "cc", "cpp", "cxx", "hpp", "hh": return "C++"
        case "java": return "Java"
        case "kt", "kts": return "Kotlin"
        case "js", "jsx", "mjs", "cjs": return "JavaScript"
        case "ts", "tsx": return "TypeScript"
        case "py": return "Python"
        case "rb": return "Ruby"
        case "go": return "Go"
        case "rs": return "Rust"
        case "cs": return "C#"
        case "php": return "PHP"
        case "scala": return "Scala"
        case "groovy", "gradle": return "Groovy"
        case "dart": return "Dart"
        case "lua": return "Lua"
        case "pl", "pm": return "Perl"
        case "sh", "bash", "zsh", "fish", "ps1": return "Shell"
        case "html", "htm": return "HTML"
        case "css", "scss", "sass", "less": return "CSS"
        case "vue": return "Vue"
        case "svelte": return "Svelte"
        case "sql": return "SQL"
        // Prose/data formats (Markdown, JSON, YAML, Property List/Strings) are
        // intentionally excluded to match GitHub's language statistics.
        case "xml", "xib", "storyboard": return "XML"
        case "proto": return "Protocol Buffer"
        case "ex", "exs": return "Elixir"
        case "erl", "hrl": return "Erlang"
        case "hs": return "Haskell"
        case "clj", "cljs": return "Clojure"
        case "r": return "R"
        case "ml", "mli": return "OCaml"
        case "zig": return "Zig"
        default: return nil
        }
    }
}
