import Foundation
import PlatformKit

/// One downloadable GitHub release asset.
struct AppUpdateAsset: Identifiable, Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let size: Int?

    var id: String { name }
}

/// A GitHub release that is newer than the running build.
struct AppUpdateInfo: Identifiable, Equatable, Sendable {
    let version: String
    let name: String
    let htmlURL: URL
    let notes: String
    let assets: [AppUpdateAsset]

    var id: String { version }

    /// Prefers the app zip published by the release workflow, then any macOS
    /// zip so older or custom releases still install in place.
    var preferredDownloadAsset: AppUpdateAsset? {
        let expected = "Knot-\(version)-macOS.zip"
        if let exact = assets.first(where: { $0.name == expected }) { return exact }
        if let macOSZip = assets.first(where: {
            $0.name.lowercased().hasSuffix(".zip") && $0.name.contains("macOS")
        }) {
            return macOSZip
        }
        return assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
    }

    var preferredDownloadURL: URL? { preferredDownloadAsset?.downloadURL }
    var downloadSize: Int? { preferredDownloadAsset?.size }
    var checksumAsset: AppUpdateAsset? {
        assets.first { $0.name == "SHA256SUMS.txt" }
    }
    var checksumURL: URL? { checksumAsset?.downloadURL }
}

/// Lightweight update check against the public GitHub Releases API.
///
/// The service discovers the latest compatible release and its downloadable
/// assets; `AppUpdateInstaller` handles downloading, extracting and relaunching
/// after the user confirms the update prompt. Keeping network/parsing separate
/// also lets automatic checks stay silent when offline.
enum UpdateChecker {
    /// GitHub release 资产与校验文件允许的 HTTPS host（及其子域名）。
    static let allowedReleaseHosts: Set<String> = ["github.com", "githubusercontent.com"]

    static func isAllowedAssetURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return allowedReleaseHosts.contains { allowed in
            let normalized = allowed.lowercased()
            return host == normalized || host.hasSuffix("." + normalized)
        }
    }

    private static let releasesEndpoint: URL? = URLComponents(
        string: "https://api.github.com/repos/congfeng12/Knot/releases?per_page=50"
    )?.url
    private static let fallbackFeedEndpoint: URL? = URL(
        string: "https://github.com/congfeng12/Knot/releases.atom"
    )

    static func currentAppVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Returns the newest published release matching the current channel.
    ///
    /// Uses the releases list endpoint instead of `/releases/latest`: GitHub's
    /// "latest" endpoint ignores prereleases, so a beta build could never see a
    /// newer beta release.
    static func latestRelease(
        token: String? = nil,
        currentVersion: String = currentAppVersion()
    ) async throws -> AppUpdateInfo? {
        if DebugFlags.isOn("KNOT_FORCE_UPDATE_FEED") {
            return try await latestReleaseFromFeed(currentVersion: currentVersion)
        }
        do {
            return try await latestReleaseFromAPI(
                token: token,
                currentVersion: currentVersion
            )
        } catch let apiError {
            // GitHub's anonymous REST API is limited to 60 requests/hour per
            // IP and answers 403 when exhausted. The public releases Atom feed
            // lives on github.com, so fall back to it and synthesize the
            // standard release asset URLs instead of failing the update check.
            do {
                return try await latestReleaseFromFeed(currentVersion: currentVersion)
            } catch {
                throw apiError
            }
        }
    }

    private static func latestReleaseFromAPI(
        token: String?,
        currentVersion: String
    ) async throws -> AppUpdateInfo? {
        guard let endpoint = releasesEndpoint else { return nil }
        var request = URLRequest(url: endpoint)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Knot/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            // An authenticated request avoids the low anonymous rate limit.
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 15

        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 1024 * 1024)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateCheckError.httpStatus(http.statusCode)
        }
        return latestRelease(fromJSON: data, currentVersion: currentVersion)
    }

    private static func latestReleaseFromFeed(currentVersion: String) async throws -> AppUpdateInfo? {
        guard let endpoint = fallbackFeedEndpoint else { return nil }
        var request = URLRequest(url: endpoint)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Knot/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 2 * 1024 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateCheckError.httpStatus(http.statusCode)
        }
        let entries = GitHubReleaseFeed.parse(data)
        let includePrereleases = isPrereleaseVersion(currentVersion)
        let candidates: [AppUpdateInfo] = entries.compactMap { entry in
            let version = normalizedVersion(entry.tag)
            if !includePrereleases && isPrereleaseVersion(version) {
                return nil
            }
            let zipName = "Knot-\(version)-macOS.zip"
            let dmgName = "Knot-\(version).dmg"
            var assets: [AppUpdateAsset] = []
            for assetName in [zipName, dmgName, "SHA256SUMS.txt"] {
                guard let url = assetURL(tag: entry.tag, name: assetName) else { continue }
                assets.append(AppUpdateAsset(name: assetName, downloadURL: url, size: nil))
            }
            return AppUpdateInfo(
                version: version,
                name: entry.title,
                htmlURL: entry.htmlURL,
                notes: entry.notes,
                assets: assets
            )
        }
        return candidates.max { lhs, rhs in
            compare(lhs.version, rhs.version) == .orderedAscending
        }
    }

    private static func assetURL(tag: String, name: String) -> URL? {
        guard let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(
            string: "https://github.com/congfeng12/Knot/releases/download/\(encodedTag)/\(encodedName)"
        )
    }

    /// Parses the GitHub releases list and picks the highest semantic version
    /// appropriate for `currentVersion`. Prereleases are offered to builds that
    /// are themselves prereleases (for example `0.3.0-beta` -> `0.3.1-beta`).
    static func latestRelease(fromJSON data: Data, currentVersion: String) -> AppUpdateInfo? {
        guard let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        let includePrereleases = isPrereleaseVersion(currentVersion)
        let candidates: [AppUpdateInfo] = objects.compactMap { object in
            guard object["draft"] as? Bool != true,
                  let tag = object["tag_name"] as? String,
                  let urlString = object["html_url"] as? String,
                  let url = URL(string: urlString),
                  isAllowedAssetURL(url) else { return nil }
            let version = normalizedVersion(tag)
            let prerelease = object["prerelease"] as? Bool ?? false
            if !includePrereleases && (prerelease || isPrereleaseVersion(version)) {
                return nil
            }
            let assets: [AppUpdateAsset] = (object["assets"] as? [[String: Any]] ?? []).compactMap { asset in
                guard let assetName = asset["name"] as? String, !assetName.isEmpty,
                      let downloadString = asset["browser_download_url"] as? String,
                      let downloadURL = URL(string: downloadString),
                      isAllowedAssetURL(downloadURL) else {
                    return nil
                }
                return AppUpdateAsset(
                    name: assetName,
                    downloadURL: downloadURL,
                    size: asset["size"] as? Int
                )
            }
            return AppUpdateInfo(
                version: version,
                name: object["name"] as? String ?? tag,
                htmlURL: url,
                notes: object["body"] as? String ?? "",
                assets: assets
            )
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.max { lhs, rhs in
            compare(lhs.version, rhs.version) == .orderedAscending
        }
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

    static func isPrereleaseVersion(_ value: String) -> Bool {
        !parsed(value).prerelease.isEmpty
    }

    private static func parsed(_ value: String) -> (numbers: [Int], prerelease: [String]) {
        let normalized = normalizedVersion(value)
        let withoutBuild = normalized
            .split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? normalized
        let pieces = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = pieces.first.map(String.init) ?? ""
        let numbers = core
            .split(separator: ".")
            .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let prerelease: [String]
        if pieces.count > 1 {
            prerelease = String(pieces[1]).split(separator: ".").map(String.init)
        } else {
            prerelease = []
        }
        return (numbers, prerelease)
    }

    private static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = parsed(lhs)
        let right = parsed(rhs)
        let count = max(left.numbers.count, right.numbers.count)
        for index in 0..<count {
            let l = index < left.numbers.count ? left.numbers[index] : 0
            let r = index < right.numbers.count ? right.numbers[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        if left.prerelease.isEmpty && right.prerelease.isEmpty { return .orderedSame }
        if left.prerelease.isEmpty { return .orderedDescending }
        if right.prerelease.isEmpty { return .orderedAscending }
        let shared = min(left.prerelease.count, right.prerelease.count)
        for index in 0..<shared {
            let l = left.prerelease[index]
            let r = right.prerelease[index]
            if l == r { continue }
            let ln = Int(l)
            let rn = Int(r)
            if let ln, let rn { return ln < rn ? .orderedAscending : .orderedDescending }
            if ln != nil { return .orderedAscending }
            if rn != nil { return .orderedDescending }
            return l < r ? .orderedAscending : .orderedDescending
        }
        if left.prerelease.count == right.prerelease.count { return .orderedSame }
        return left.prerelease.count < right.prerelease.count ? .orderedAscending : .orderedDescending
    }
}

enum UpdateCheckError: LocalizedError, Sendable {
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            if code == 403 || code == 429 {
                return L10n.tFormat(
                    "更新检查被 GitHub 限流（HTTP %d），请稍后重试或在设置中配置 GitHub 令牌。",
                    code
                )
            }
            return L10n.tFormat("更新服务返回 HTTP %d", code)
        }
    }
}
