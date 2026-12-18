import Foundation

/// One release entry parsed from GitHub's public Atom feed
/// (`https://github.com/<owner>/<repo>/releases.atom`).
public struct GitHubReleaseFeedEntry: Equatable, Sendable {
    public let tag: String
    public let title: String
    public let htmlURL: URL
    public let notes: String
    public let updated: String

    public init(tag: String, title: String, htmlURL: URL, notes: String, updated: String) {
        self.tag = tag
        self.title = title
        self.htmlURL = htmlURL
        self.notes = notes
        self.updated = updated
    }
}

/// Lightweight parser for GitHub's release Atom feed. The feed is served from
/// github.com rather than api.github.com, so it remains available when the
/// anonymous REST API rate limit returns HTTP 403.
public enum GitHubReleaseFeed {
    public static func parse(_ data: Data) -> [GitHubReleaseFeedEntry] {
        let xml = String(decoding: data, as: UTF8.self)
        let bodies = matches(
            "<entry\\b[^>]*>(.*?)</entry>",
            in: xml,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        )
        return bodies.compactMap { parseEntry($0) }
    }

    private static func parseEntry(_ body: String) -> GitHubReleaseFeedEntry? {
        let linkTag = firstMatch(
            "<link\\b[^>]*rel\\s*=\\s*\"alternate\"[^>]*>",
            in: body,
            options: [.caseInsensitive]
        ) ?? firstMatch(
            "<link\\b[^>]*/releases/tag/[^>]*>",
            in: body,
            options: [.caseInsensitive]
        )
        guard let linkTag,
              let href = firstGroup("href\\s*=\\s*\"([^\"]+)\"", in: linkTag, options: [.caseInsensitive]),
              let url = URL(string: decodeEntities(href)) else {
            return nil
        }
        let id = firstGroup("<id[^>]*>(.*?)</id>", in: body, options: [.dotMatchesLineSeparators, .caseInsensitive])
        guard let tag = tag(from: url, id: id) else { return nil }
        let rawTitle = firstGroup("<title[^>]*>(.*?)</title>", in: body, options: [.dotMatchesLineSeparators, .caseInsensitive])
        let title = rawTitle.map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? tag
        let updated = firstGroup("<updated[^>]*>(.*?)</updated>", in: body, options: [.dotMatchesLineSeparators, .caseInsensitive]) ?? ""
        let content = firstGroup("<content[^>]*>(.*?)</content>", in: body, options: [.dotMatchesLineSeparators, .caseInsensitive]) ?? ""
        let html = decodeEntities(content)
        return GitHubReleaseFeedEntry(
            tag: tag,
            title: title.isEmpty ? tag : title,
            htmlURL: url,
            notes: plainText(fromHTML: html),
            updated: updated
        )
    }

    private static func tag(from url: URL, id: String?) -> String? {
        let components = url.pathComponents
        if let index = components.firstIndex(of: "tag"), components.indices.contains(index + 1) {
            return components[index + 1]
        }
        if let id, let slash = id.lastIndex(of: "/") {
            let value = String(id[id.index(after: slash)...])
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func plainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html
        let breaks = [
            "</p>", "</li>", "</h1>", "</h2>", "</h3>", "</h4>", "</h5>", "</h6>",
            "<br>", "<br/>", "<br />",
        ]
        for token in breaks {
            text = text.replacingOccurrences(of: token, with: "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var text = value
        let named: [(String, String)] = [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
            ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
        ]
        for (entity, replacement) in named {
            text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        guard text.contains("&#") else { return text }
        let regex = try? NSRegularExpression(pattern: "&#(?:x([0-9A-Fa-f]+)|([0-9]+));")
        guard let regex else { return text }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let hexRange = match.range(at: 1)
            let decRange = match.range(at: 2)
            let scalarValue: UInt32?
            if hexRange.location != NSNotFound {
                scalarValue = UInt32(source.substring(with: hexRange), radix: 16)
            } else if decRange.location != NSNotFound {
                scalarValue = UInt32(source.substring(with: decRange), radix: 10)
            } else {
                scalarValue = nil
            }
            guard let scalarValue, let scalar = UnicodeScalar(scalarValue) else { continue }
            mutable.replaceCharacters(in: match.range, with: String(Character(scalar)))
        }
        return mutable as String
    }

    private static func matches(
        _ pattern: String,
        in string: String,
        options: NSRegularExpression.Options
    ) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let source = string as NSString
        return regex.matches(in: string, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: string) else {
                return nil
            }
            return String(string[range])
        }
    }

    private static func firstMatch(
        _ pattern: String,
        in string: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let source = string as NSString
        guard let match = regex.firstMatch(in: string, range: NSRange(location: 0, length: source.length)),
              let range = Range(match.range, in: string) else {
            return nil
        }
        return String(string[range])
    }

    private static func firstGroup(
        _ pattern: String,
        in string: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let source = string as NSString
        guard let match = regex.firstMatch(in: string, range: NSRange(location: 0, length: source.length)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: string) else {
            return nil
        }
        return String(string[range])
    }
}
