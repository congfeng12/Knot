import Foundation

/// A GitHub release that is newer than the running build.
struct AppUpdateInfo: Identifiable, Equatable, Sendable {
    let version: String
    let name: String
    let htmlURL: URL
    let notes: String

    var id: String { version }
}

/// Lightweight update check against the public GitHub Releases API.
///
/// Knot does not ship an embedded updater; this service only discovers a
/// release and opens its download page. Keeping the network/parsing separate
/// from the Settings view makes the behaviour testable and lets automatic
/// checks stay silent when offline.
enum UpdateChecker {
    private static let endpoint: URL? = URLComponents(
        string: "https://api.github.com/repos/congfeng12/Knot/releases/latest"
    )?.url

    static func latestRelease(token: String? = nil) async throws -> AppUpdateInfo? {
        guard let endpoint else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            // An authenticated request avoids the low anonymous rate limit.
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateCheckError.httpStatus(http.statusCode)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let urlString = object["html_url"] as? String,
              let url = URL(string: urlString)
        else { return nil }

        let version = normalizedVersion(tag)
        return AppUpdateInfo(
            version: version,
            name: object["name"] as? String ?? tag,
            htmlURL: url,
            notes: object["body"] as? String ?? ""
        )
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    static func normalizedVersion(_ value: String) -> String {
        var version = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if version.lowercased().hasPrefix("v") {
            version.removeFirst()
        }
        return version
    }

    private static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = components(lhs)
        let right = components(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func components(_ value: String) -> [Int] {
        normalizedVersion(value)
            .split(separator: "-", maxSplits: 1)
            .first?
            .split(separator: ".")
            .map { Int($0.prefix { $0.isNumber }) ?? 0 }
            ?? []
    }
}

enum UpdateCheckError: LocalizedError, Sendable {
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return L10n.tFormat("更新服务返回 HTTP %d", code)
        }
    }
}
