import Foundation

/// Locally persisted token usage for DeepSeek requests made by Knot. DeepSeek
/// has no public per-day cost endpoint, so the app records the usage returned
/// by each chat completion and estimates cost from the published unit prices.
public struct DeepSeekUsageRecord: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let model: String
    public let promptTokens: Int
    public let completionTokens: Int
    public let totalTokens: Int
    public let cacheHitTokens: Int
    public let costCNY: Decimal

    public init(
        timestamp: Date,
        model: String,
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int,
        cacheHitTokens: Int,
        costCNY: Decimal
    ) {
        self.timestamp = timestamp
        self.model = model
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.cacheHitTokens = cacheHitTokens
        self.costCNY = costCNY
    }
}

public struct DeepSeekTodayUsage: Sendable, Equatable {
    public let costCNY: Decimal
    public let totalTokens: Int
    public let promptTokens: Int
    public let completionTokens: Int
    public let requests: Int

    public static let zero = DeepSeekTodayUsage(
        costCNY: .zero,
        totalTokens: 0,
        promptTokens: 0,
        completionTokens: 0,
        requests: 0
    )

    public init(
        costCNY: Decimal,
        totalTokens: Int,
        promptTokens: Int,
        completionTokens: Int,
        requests: Int
    ) {
        self.costCNY = costCNY
        self.totalTokens = totalTokens
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.requests = requests
    }
}

/// Published DeepSeek pricing in CNY per million tokens. Peak hours are
/// Monday–Friday 09:00–12:00 and 14:00–18:00 Beijing time; off-peak is half
/// price. Chinese public holidays are not modelled, so the UI labels the cost
/// as an estimate.
public enum DeepSeekPricing {
    public static func costCNY(
        model: String,
        promptTokens: Int,
        completionTokens: Int,
        cacheHitTokens: Int,
        date: Date
    ) -> Decimal {
        let peak = isPeakHour(date)
        let rates = unitRates(for: model, peak: peak)
        let prompt = max(promptTokens, 0)
        let hit = max(min(cacheHitTokens, prompt), 0)
        let miss = max(prompt - hit, 0)
        let completion = max(completionTokens, 0)
        return (Decimal(hit) * rates.cacheHit
            + Decimal(miss) * rates.cacheMiss
            + Decimal(completion) * rates.output) / Decimal(1_000_000)
    }

    public static func isPeakHour(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
        let components = calendar.dateComponents([.weekday, .hour], from: date)
        guard let weekday = components.weekday, let hour = components.hour else {
            return false
        }
        // Calendar weekday: 1 = Sunday, 7 = Saturday.
        guard (2...6).contains(weekday) else { return false }
        return (hour >= 9 && hour < 12) || (hour >= 14 && hour < 18)
    }

    private struct UnitRates {
        let cacheHit: Decimal
        let cacheMiss: Decimal
        let output: Decimal
    }

    private static func unitRates(for model: String, peak: Bool) -> UnitRates {
        let lower = model.lowercased()
        let isPro = lower.contains("v4-pro")
            || lower.contains("reasoner")
            || lower.contains("pro")
        if isPro {
            return peak
                ? UnitRates(cacheHit: Decimal(string: "0.30") ?? .zero,
                            cacheMiss: Decimal(string: "9.0") ?? .zero,
                            output: Decimal(string: "27.0") ?? .zero)
                : UnitRates(cacheHit: Decimal(string: "0.15") ?? .zero,
                            cacheMiss: Decimal(string: "4.5") ?? .zero,
                            output: Decimal(string: "13.5") ?? .zero)
        }
        return peak
            ? UnitRates(cacheHit: Decimal(string: "0.04") ?? .zero,
                        cacheMiss: Decimal(string: "2.0") ?? .zero,
                        output: Decimal(string: "8.0") ?? .zero)
            : UnitRates(cacheHit: Decimal(string: "0.02") ?? .zero,
                        cacheMiss: Decimal(string: "1.0") ?? .zero,
                        output: Decimal(string: "4.0") ?? .zero)
    }
}

/// Small JSON ledger of today's DeepSeek token usage. Keeps at most seven days
/// of records and writes atomically so a crash never leaves half a JSON file.
public struct DeepSeekUsageLedger: Sendable {
    public let fileURL: URL
    /// Serialises read-modify-write cycles from concurrent AI completions and
    /// the Settings quota refresh, which can run on different executors.
    private static let ioLock = NSLock()

    public init(fileURL: URL = DeepSeekUsageLedger.defaultFileURL) {
        self.fileURL = fileURL
    }

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Knot/Cache", isDirectory: true)
            .appendingPathComponent("ai-usage-ledger.json", isDirectory: false)
    }

    @discardableResult
    public func record(
        model: String,
        usage: AIUsage,
        date: Date = Date()
    ) -> Bool {
        let cost = DeepSeekPricing.costCNY(
            model: model,
            promptTokens: usage.promptTokens,
            completionTokens: usage.completionTokens,
            cacheHitTokens: usage.cacheHitTokens,
            date: date
        )
        let record = DeepSeekUsageRecord(
            timestamp: date,
            model: model,
            promptTokens: usage.promptTokens,
            completionTokens: usage.completionTokens,
            totalTokens: usage.totalTokens,
            cacheHitTokens: usage.cacheHitTokens,
            costCNY: cost
        )
        Self.ioLock.lock()
        defer { Self.ioLock.unlock() }
        var records = loadUnlocked()
        records.append(record)
        let cutoff = date.addingTimeInterval(-7 * 24 * 3600)
        records.removeAll { $0.timestamp < cutoff }
        return save(records)
    }

    public func load() -> [DeepSeekUsageRecord] {
        Self.ioLock.lock()
        defer { Self.ioLock.unlock() }
        return loadUnlocked()
    }

    private func loadUnlocked() -> [DeepSeekUsageRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([DeepSeekUsageRecord].self, from: data)) ?? []
    }

    public func today(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DeepSeekTodayUsage {
        Self.ioLock.lock()
        let allRecords = loadUnlocked()
        Self.ioLock.unlock()
        let records = allRecords.filter { calendar.isDate($0.timestamp, inSameDayAs: now) }
        guard !records.isEmpty else { return .zero }
        var cost = Decimal.zero
        var totalTokens = 0
        var promptTokens = 0
        var completionTokens = 0
        for record in records {
            cost += max(record.costCNY, .zero)
            totalTokens = Self.saturatingAdd(totalTokens, record.totalTokens)
            promptTokens = Self.saturatingAdd(promptTokens, record.promptTokens)
            completionTokens = Self.saturatingAdd(completionTokens, record.completionTokens)
        }
        return DeepSeekTodayUsage(
            costCNY: cost,
            totalTokens: totalTokens,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            requests: records.count
        )
    }

    private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let safeRHS = max(rhs, 0)
        let (sum, overflow) = lhs.addingReportingOverflow(safeRHS)
        return overflow ? Int.max : sum
    }

    private func save(_ records: [DeepSeekUsageRecord]) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}
