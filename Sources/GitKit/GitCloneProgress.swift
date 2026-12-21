import Foundation

/// Incremental progress derived from `git clone --progress` stderr lines.
///
/// Git emits several independent phases, each with its own percentage. A raw
/// percentage therefore jumps back to 0 at every phase boundary. This parser
/// maps each phase into a slice of the overall clone progress so the UI bar
/// only moves forward while still honoring the real `Receiving objects`,
/// `Resolving deltas` and `Updating files` percentages.
public struct GitCloneProgress: Equatable, Sendable {
    public enum Stage: Int, CaseIterable, Equatable, Sendable {
        case preparing
        case enumerating
        case counting
        case compressing
        case receiving
        case resolving
        case updating
        case completed

        /// Overall progress fraction where this stage starts.
        var baseFraction: Double {
            switch self {
            case .preparing: return 0
            case .enumerating: return 0.01
            case .counting: return 0.02
            case .compressing: return 0.05
            case .receiving: return 0.08
            case .resolving: return 0.80
            case .updating: return 0.94
            case .completed: return 1
            }
        }

        /// Portion of the overall bar covered by this stage.
        var spanFraction: Double {
            switch self {
            case .preparing: return 0
            case .enumerating: return 0.01
            case .counting: return 0.03
            case .compressing: return 0.03
            case .receiving: return 0.72
            case .resolving: return 0.14
            case .updating: return 0.06
            case .completed: return 0
            }
        }
    }

    public private(set) var stage: Stage = .preparing
    /// Overall monotonic progress in `0...1`.
    public private(set) var fraction: Double = 0
    /// Latest percentage reported by the active Git phase, when present.
    public private(set) var stageFraction: Double?
    /// True once Git has reported at least one usable percentage.
    public private(set) var hasMeasuredProgress = false
    /// Latest progress line (without control characters), useful as a status.
    public private(set) var detail: String?

    public init() {}

    /// Consumes one stderr line (or carriage-return-delimited progress record).
    /// Returns true when any visible progress field changed.
    @discardableResult
    public mutating func consume(_ rawLine: String) -> Bool {
        let line = rawLine
            .replacingOccurrences(of: "\u{001B}[0K", with: "")
            .replacingOccurrences(of: "\u{001B}[A", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        let previous = self
        detail = String(line.prefix(240))

        guard let detected = Self.detectStage(in: line) else {
            return self != previous
        }
        // A late line from an earlier phase must not move the bar backwards.
        guard detected.rawValue >= stage.rawValue else {
            return self != previous
        }
        stage = detected

        guard let percentage = Self.percentage(in: line),
              detected.spanFraction > 0 else {
            return self != previous
        }
        stageFraction = percentage
        hasMeasuredProgress = true
        let mapped = detected.baseFraction + detected.spanFraction * percentage
        fraction = max(fraction, min(max(mapped, 0), 1))
        if stage == .updating, percentage >= 1 {
            fraction = 1
        }
        return self != previous
    }

    /// Marks the clone as fully complete after Git and repository activation
    /// both succeeded.
    public mutating func complete() {
        stage = .completed
        fraction = 1
        stageFraction = 1
        hasMeasuredProgress = true
    }

    private static func detectStage(in line: String) -> Stage? {
        let lower = line.lowercased()
        if lower.contains("cloning into") { return .preparing }
        if lower.contains("enumerating objects") { return .enumerating }
        if lower.contains("counting objects") { return .counting }
        if lower.contains("compressing objects") { return .compressing }
        if lower.contains("receiving objects") { return .receiving }
        if lower.contains("resolving deltas") { return .resolving }
        if lower.contains("updating files")
            || lower.contains("checking out files")
            || lower.contains("filtering content")
            || lower.contains("checking connectivity") {
            return .updating
        }
        return nil
    }

    /// Extracts the percentage immediately preceding `%`, e.g. `42` from
    /// `Receiving objects:  42% (42/100), 1.2 MiB`.
    private static func percentage(in line: String) -> Double? {
        guard let percent = line.firstIndex(of: "%"), percent > line.startIndex else {
            return nil
        }
        var digits = ""
        var index = line.index(before: percent)
        while index >= line.startIndex, line[index].isNumber {
            digits.insert(line[index], at: digits.startIndex)
            if index == line.startIndex { break }
            index = line.index(before: index)
        }
        guard !digits.isEmpty, let value = Double(digits) else { return nil }
        return min(max(value / 100, 0), 1)
    }
}
