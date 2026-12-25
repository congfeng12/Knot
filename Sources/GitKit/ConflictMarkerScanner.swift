import Foundation

/// Scans a working-tree text file for unresolved merge conflict markers.
public enum ConflictMarkerScanner {
    public enum Result: Equatable, Sendable {
        case clean
        case markersFound(line: Int, marker: String)
        case binary
        case missing
        case unknown(String)
    }


    /// 快速检查一段文本是否仍包含未解决的冲突起始或结束标记。
    public static func containsMarkers(in content: String) -> Bool {
        let lessMarker = String(repeating: "<", count: 7)
        let greaterMarker = String(repeating: ">", count: 7)
        return content.components(separatedBy: .newlines).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(lessMarker) || trimmed.hasPrefix(greaterMarker) {
                return true
            }
            return trimmed.count >= 7 && trimmed.allSatisfy { $0 == "=" }
        }
    }

    /// Scans at most 8 MiB of the file; larger files return `.unknown` so the
    /// caller can ask for confirmation instead of silently allowing them.
    public static func scan(
        url: URL,
        markerSize: Int = 7,
        maxBytes: Int = 8 * 1024 * 1024
    ) -> Result {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .missing
        }
        if isDirectory.boolValue { return .missing }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let type = attributes[.type] as? FileAttributeType, type == .typeSymbolicLink {
                return .clean
            }
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            if size > maxBytes {
                return .unknown("文件较大，未自动检查冲突标记")
            }
            let data = try Data(contentsOf: url)
            if data.prefix(8 * 1024).contains(0) {
                return .binary
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return .unknown("文件不是有效的 UTF-8 文本")
            }
            let required = max(7, markerSize)
            let lessMarker = String(repeating: "<", count: 7) + " "
            let baseMarker = String(repeating: "|", count: 7) + " "
            let equalMarker = String(repeating: "=", count: 7)
            let greaterMarker = String(repeating: ">", count: 7) + " "
            let markers: [(Character, String)] = [
                ("<", lessMarker),
                ("|", baseMarker),
                ("=", equalMarker),
                (">", greaterMarker),
            ]
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let lineText = String(line)
                for (character, label) in markers {
                    let count = lineText.prefix { $0 == character }.count
                    guard count >= required else { continue }
                    if character == "=" {
                        if lineText.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == "=" }) {
                            return .markersFound(line: index + 1, marker: label)
                        }
                    } else if lineText.hasPrefix(String(repeating: character, count: required)) {
                        return .markersFound(line: index + 1, marker: label)
                    }
                }
            }
            return .clean
        } catch {
            return .unknown(error.localizedDescription)
        }
    }
}
