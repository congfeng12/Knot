import Foundation

public enum HTTPResponseLimitError: Error, LocalizedError, Sendable {
    case tooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .tooLarge(let bytes):
            return "响应内容超过 \(bytes / 1024) KB 上限，已中止。"
        }
    }
}

/// Reads an HTTP response body with a hard byte cap. Mirrors the streaming
/// approach used by repository visibility checks so a malicious proxy or
/// misbehaving endpoint cannot force the app to buffer hundreds of megabytes.
public enum HTTPResponseReader {
    public static func read(
        _ request: URLRequest,
        session: URLSession = .shared,
        maxBytes: Int = 4 * 1024 * 1024
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.expectedContentLength > Int64(maxBytes) {
            throw HTTPResponseLimitError.tooLarge(maxBytes)
        }
        var data = Data()
        let expected = max(http.expectedContentLength, 0)
        data.reserveCapacity(Int(min(expected, Int64(maxBytes))))
        for try await byte in bytes {
            guard data.count < maxBytes else {
                throw HTTPResponseLimitError.tooLarge(maxBytes)
            }
            data.append(byte)
        }
        return (data, http)
    }
}
