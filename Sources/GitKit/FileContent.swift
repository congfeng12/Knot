import Foundation

/// Which snapshot of a file should be read for a read-only preview.
public enum FileContentSource: Sendable, Hashable {
    /// Current file on disk (working tree / untracked file).
    case workingTree
    /// Staged blob in the index (stage 0).
    case index
    /// Blob at the given commit OID.
    case commit(String)
}

public extension GitRepository {
    /// Maximum size accepted for a text preview. Mirrors the untracked diff
    /// safety limit so previewing a huge Markdown file cannot balloon memory.
    static let maxPreviewBytes = 2 * 1024 * 1024

    /// Reads a UTF-8 text file from the working tree, index or a commit.
    ///
    /// Returns `nil` when the path does not exist in the requested snapshot
    /// (for example a deleted file). Binary, non-UTF-8, symlink and oversized
    /// files throw a localized error for the preview pane to show.
    func textFile(path: String, source: FileContentSource) async throws -> String? {
        guard !path.isEmpty else { return nil }
        switch source {
        case .workingTree:
            return try workingTreeTextFile(path: path)
        case .index:
            return try await blobTextFile(spec: ":0:\(path)", path: path)
        case .commit(let oid):
            guard Self.isValidObjectID(oid) else {
                throw GitError.invalidOutput(command: "cat-file", detail: "提交 ID 无效")
            }
            return try await blobTextFile(spec: "\(oid):\(path)", path: path)
        }
    }

    /// Synchronous working-tree text read for instant Markdown previews.
    public func workingTreeTextFile(path: String) throws -> String? {
        let fileURL = try fileURL(forRelativePath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
            return nil
        }
        guard !isDirectory.boolValue else {
            throw GitError.invalidOutput(command: "preview", detail: "路径是目录，无法预览。")
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch {
            throw GitError.io("无法读取文件：\(path)（\(error.localizedDescription)）")
        }
        if (attributes[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw GitError.invalidOutput(command: "preview", detail: "符号链接不支持预览。")
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= Self.maxPreviewBytes else {
            throw GitError.invalidOutput(command: "preview", detail: "文件超过 2 MiB，无法预览。")
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw GitError.io("无法读取文件：\(path)（\(error.localizedDescription)）")
        }
        return try Self.decodePreviewText(data, path: path)
    }

    private func blobTextFile(spec: String, path: String) async throws -> String? {
        let typeResult = try await run(["cat-file", "-t", spec])
        guard typeResult.exitCode == 0 else { return nil }
        let objectType = typeResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard objectType == "blob" else {
            throw GitError.invalidOutput(command: "cat-file", detail: "路径不是普通文件，无法预览。")
        }
        let sizeResult = try await run(["cat-file", "-s", spec])
        guard sizeResult.exitCode == 0,
              let size = Int(sizeResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        guard size <= Self.maxPreviewBytes else {
            throw GitError.invalidOutput(command: "preview", detail: "文件超过 2 MiB，无法预览。")
        }
        let blob = try await runChecked(
            ["cat-file", "blob", spec],
            options: GitRunOptions(timeout: 30)
        )
        return try Self.decodePreviewText(blob.stdout, path: path)
    }

    private static func decodePreviewText(_ data: Data, path: String) throws -> String {
        if data.prefix(8 * 1024).contains(0) {
            throw GitError.invalidOutput(command: "preview", detail: "二进制文件无法预览。")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw GitError.invalidOutput(command: "preview", detail: "文件不是 UTF-8 文本，无法预览。")
        }
        return text
    }

    private static func isValidObjectID(_ value: String) -> Bool {
        (7...64).contains(value.count) && value.allSatisfy(\.isHexDigit)
    }
}
