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

/// Redirect behavior for bounded HTTP reads.
public enum HTTPRedirectPolicy: Sendable {
    case rejectAll
    case sameHost
    case follow
    /// 仅允许 HTTPS 且目标 host 在给定域名或其子域名内。
    case httpsHosts(Set<String>)
}

/// Reads an HTTP response body with a hard byte cap using chunked URLSession
/// data delivery (no per-byte AsyncBytes overhead) and explicit task
/// cancellation. Mirrors the streaming approach used by repository visibility
/// checks so a malicious proxy cannot force the app to buffer large bodies.
public enum HTTPResponseReader {
    private static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return configuration
    }

    public static func read(
        _ request: URLRequest,
        session: URLSession? = nil,
        maxBytes: Int = 4 * 1024 * 1024,
        redirectPolicy: HTTPRedirectPolicy = .sameHost
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let limit = max(0, maxBytes)
        let configuration = session?.configuration ?? defaultConfiguration()
        let collector = HTTPDataCollector(maxBytes: limit, redirectPolicy: redirectPolicy)
        let effectiveSession = URLSession(
            configuration: configuration,
            delegate: collector,
            delegateQueue: nil
        )
        defer { effectiveSession.invalidateAndCancel() }
        return try await collector.run(request: request, session: effectiveSession)
    }
}

private final class HTTPDataCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let redirectPolicy: HTTPRedirectPolicy
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(data: Data, response: HTTPURLResponse), Error>?
    private var data = Data()
    private var response: HTTPURLResponse?
    private var task: URLSessionDataTask?
    private var finished = false
    private var cancelled = false

    init(maxBytes: Int, redirectPolicy: HTTPRedirectPolicy) {
        self.maxBytes = maxBytes
        self.redirectPolicy = redirectPolicy
    }

    func run(
        request: URLRequest,
        session: URLSession
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled || finished {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()

                let task = session.dataTask(with: request)
                lock.lock()
                if cancelled || finished {
                    lock.unlock()
                    task.cancel()
                    return
                }
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<(data: Data, response: HTTPURLResponse), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        self.task = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        switch redirectPolicy {
        case .rejectAll:
            completionHandler(nil)
        case .follow:
            completionHandler(request)
        case .sameHost:
            guard let original = task.originalRequest?.url,
                  let target = request.url,
                  let originalHost = original.host?.lowercased(),
                  let targetHost = target.host?.lowercased(),
                  originalHost == targetHost else {
                completionHandler(nil)
                return
            }
            if original.scheme?.lowercased() == "https",
               target.scheme?.lowercased() != "https" {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        case .httpsHosts(let allowedHosts):
            guard let target = request.url,
                  target.scheme?.lowercased() == "https",
                  let targetHost = target.host?.lowercased() else {
                completionHandler(nil)
                return
            }
            let allowed = allowedHosts.contains { allowedHost in
                let host = allowedHost.lowercased()
                return targetHost == host || targetHost.hasSuffix("." + host)
            }
            completionHandler(allowed ? request : nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            completionHandler(.cancel)
            dataTask.cancel()
            finish(.failure(HTTPResponseLimitError.tooLarge(maxBytes)))
            return
        }
        lock.lock()
        self.response = http
        let expected = max(http.expectedContentLength, 0)
        if data.count < maxBytes {
            data.reserveCapacity(Int(min(expected, Int64(maxBytes))))
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let remaining = max(0, maxBytes - self.data.count)
        if data.count > remaining {
            self.data.append(data.prefix(remaining))
            lock.unlock()
            dataTask.cancel()
            finish(.failure(HTTPResponseLimitError.tooLarge(maxBytes)))
            return
        }
        self.data.append(data)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(.failure(error))
            return
        }
        lock.lock()
        let response = self.response
        let data = self.data
        lock.unlock()
        guard let response else {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        finish(.success((data: data, response: response)))
    }
}
