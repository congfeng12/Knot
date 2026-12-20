import AppKit
import Foundation
import GitKit

/// Precomputed layout facts for one file diff. Building this walks every line,
/// so it is kept out of `FileDiffView.body` and cached by a content/version key.
struct DiffPresentation: Sendable {
    struct SideWidths: Sendable {
        let old: CGFloat
        let new: CGFloat
    }

    enum SideBySideItem: Identifiable, Sendable {
        case header(DiffHunk, Int)
        case row(AlignedDiffRow)

        var id: String {
            switch self {
            case .header(let hunk, let index):
                return "h-\(index)-\(hunk.id)"
            case .row(let row):
                return "r-\(row.id)"
            }
        }
    }

    struct UnifiedLineRow: Identifiable, Sendable {
        let id: Int
        let line: DiffLine
    }

    enum UnifiedItem: Identifiable, Sendable {
        case header(DiffHunk, Int)
        case line(UnifiedLineRow)

        var id: String {
            switch self {
            case .header(let hunk, let index):
                return "uh-\(index)-\(hunk.id)"
            case .line(let row):
                return "ul-\(row.id)"
            }
        }
    }

    let unifiedWidth: CGFloat
    let sideWidths: SideWidths
    let sideBySideItems: [SideBySideItem]
    let unifiedItems: [UnifiedItem]

    init(file: FileDiff) {
        var longest = 0
        var oldLongest = 0
        var newLongest = 0
        var items: [DiffPresentation.SideBySideItem] = []
        items.reserveCapacity(file.hunks.reduce(0) { $0 + $1.lines.count + 1 })
        var unifiedItems: [DiffPresentation.UnifiedItem] = []
        unifiedItems.reserveCapacity(items.capacity)
        var unifiedLineID = 0

        for (index, hunk) in file.hunks.enumerated() {
            if Task.isCancelled { break }
            items.append(.header(hunk, index))
            unifiedItems.append(.header(hunk, index))
            for line in hunk.lines {
                if Task.isCancelled { break }
                let length = Self.displayLength(of: line.text)
                longest = max(longest, length)
                switch line.kind {
                case .context:
                    oldLongest = max(oldLongest, length)
                    newLongest = max(newLongest, length)
                case .deletion:
                    oldLongest = max(oldLongest, length)
                case .addition:
                    newLongest = max(newLongest, length)
                }
                unifiedItems.append(.line(UnifiedLineRow(id: unifiedLineID, line: line)))
                unifiedLineID += 1
            }
            if Task.isCancelled { break }
            items.append(contentsOf: Self.alignedRows(for: hunk).map(Self.SideBySideItem.row))
        }

        // two 30pt line-number columns + 12pt marker + text + horizontal padding
        self.unifiedWidth = 30 * 2 + 12 + CGFloat(longest) * diffMonospacedAdvance + 16 * 2 + 12
        // one 30pt line-number column + 12pt marker + text + cell padding
        self.sideWidths = SideWidths(
            old: 30 + 12 + CGFloat(oldLongest) * diffMonospacedAdvance + 36,
            new: 30 + 12 + CGFloat(newLongest) * diffMonospacedAdvance + 36
        )
        self.sideBySideItems = items
        self.unifiedItems = unifiedItems
    }

    static func lineCount(of file: FileDiff) -> Int {
        file.hunks.reduce(0) { $0 + $1.lines.count }
    }

    /// Pairs each run of deletions with the following run of additions so that a
    /// side-by-side row shows "old on the left, new on the right"; context rows
    /// appear on both sides and unpaired lines leave one side blank.
    private static func alignedRows(for hunk: DiffHunk) -> [AlignedDiffRow] {
        var rows: [AlignedDiffRow] = []
        var nextID = 0
        var index = 0
        let lines = hunk.lines

        while index < lines.count {
            if Task.isCancelled { break }
            if lines[index].kind == .context {
                rows.append(AlignedDiffRow(id: nextID, left: lines[index], right: lines[index]))
                nextID += 1
                index += 1
                continue
            }

            var deletions: [DiffLine] = []
            var additions: [DiffLine] = []
            while index < lines.count, lines[index].kind == .deletion {
                deletions.append(lines[index])
                index += 1
            }
            while index < lines.count, lines[index].kind == .addition {
                additions.append(lines[index])
                index += 1
            }

            let count = max(deletions.count, additions.count)
            for offset in 0..<count {
                if Task.isCancelled { break }
                rows.append(
                    AlignedDiffRow(
                        id: nextID,
                        left: offset < deletions.count ? deletions[offset] : nil,
                        right: offset < additions.count ? additions[offset] : nil
                    )
                )
                nextID += 1
            }
        }
        return rows
    }

    /// Tabs render wider than a single character; account for that when estimating.
    private static func displayLength(of text: String) -> Int {
        var length = 0
        for character in text {
            length += character == "\t" ? 4 : 1
        }
        return length
    }
}

struct AlignedDiffRow: Identifiable, Sendable {
    let id: Int
    let left: DiffLine?
    let right: DiffLine?
}

/// Bounded cross-view cache keyed by a caller-supplied content/version key.
/// Cache misses are built off the main actor by `FileDiffView`.
enum DiffPresentationStore {
    private final class Box: NSObject, @unchecked Sendable {
        let presentation: DiffPresentation

        init(_ presentation: DiffPresentation) {
            self.presentation = presentation
        }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 32
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    static func cached(forKey key: String) -> DiffPresentation? {
        cache.object(forKey: key as NSString)?.presentation
    }

    static func store(_ presentation: DiffPresentation, forKey key: String) {
        let cost = max(1, presentation.sideBySideItems.count * 48)
        cache.setObject(Box(presentation), forKey: key as NSString, cost: cost)
    }
}

/// Advance of one character of the 11.5pt monospaced code font, used to size
/// horizontally scrollable diff content.
let diffMonospacedAdvance: CGFloat = {
    let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    return ("0" as NSString).size(withAttributes: [.font: font]).width
}()
