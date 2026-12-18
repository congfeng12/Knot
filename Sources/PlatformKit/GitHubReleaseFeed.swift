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

/// Parser for GitHub's release Atom feed. The feed is served from github.com
/// rather than api.github.com, so it remains available when the anonymous
/// REST API rate limit returns HTTP 403.
public enum GitHubReleaseFeed {
    public static func parse(_ data: Data) -> [GitHubReleaseFeedEntry] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.entries
    }

    private struct Builder {
        var title = ""
        var updated = ""
        var content = ""
        var id = ""
        var link: URL?
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [GitHubReleaseFeedEntry] = []
        private var builder: Builder?
        private var currentElement = ""
        private var buffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            if elementName == "entry" {
                builder = Builder()
                currentElement = ""
                buffer = ""
                return
            }
            guard builder != nil else { return }
            currentElement = elementName
            buffer = ""
            if elementName == "link",
               let href = attributeDict["href"],
               let url = URL(string: href) {
                let rel = attributeDict["rel"] ?? "alternate"
                if rel == "alternate" || href.contains("/releases/tag/") {
                    builder?.link = url
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard builder != nil else { return }
            buffer += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard builder != nil, let text = String(data: CDATABlock, encoding: .utf8) else {
                return
            }
            buffer += text
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if elementName == "entry" {
                finalizeEntry()
                return
            }
            guard builder != nil, elementName == currentElement else { return }
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "title": builder?.title = text
            case "updated": builder?.updated = text
            case "content", "summary": builder?.content = text
            case "id": builder?.id = text
            default: break
            }
            currentElement = ""
            buffer = ""
        }

        private func finalizeEntry() {
            defer { builder = nil }
            guard let builder else { return }
            let tag = Self.tag(from: builder) ?? ""
            guard !tag.isEmpty, let link = builder.link else { return }
            entries.append(
                GitHubReleaseFeedEntry(
                    tag: tag,
                    title: builder.title.isEmpty ? tag : builder.title,
                    htmlURL: link,
                    notes: Self.plainText(fromHTML: builder.content),
                    updated: builder.updated
                )
            )
        }

        private static func tag(from builder: Builder) -> String? {
            if let link = builder.link,
               let index = link.pathComponents.firstIndex(of: "tag"),
               link.pathComponents.indices.contains(index + 1) {
                return link.pathComponents[index + 1]
            }
            if let slash = builder.id.lastIndex(of: "/") {
                let value = String(builder.id[builder.id.index(after: slash)...])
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
            let entities: [(String, String)] = [
                ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
            ]
            for (entity, replacement) in entities {
                text = text.replacingOccurrences(of: entity, with: replacement)
            }
            text = text.replacingOccurrences(of: "&#x([0-9A-Fa-f]+);", with: "", options: .regularExpression)
            let lines = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
