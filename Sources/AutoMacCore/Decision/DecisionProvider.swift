import Foundation

public enum DecisionProviderError: LocalizedError, Sendable {
    case missingAPIKey(ModelProviderKind)
    case httpError(statusCode: Int, body: String)
    case invalidResponse(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let kind):
            return "Missing API key for \(kind.displayName). Add it in Settings or set \(kind.environmentVariableName)."
        case .httpError(let code, let body):
            let trimmed = String(body.prefix(400))
            return "Model API error (HTTP \(code)): \(trimmed)"
        case .invalidResponse(let detail):
            return detail
        case .networkError(let detail):
            return "Network error: \(detail)"
        }
    }
}

public protocol HTTPClientProtocol: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

public final class URLSessionHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    public static let shared = URLSessionHTTPClient(timeoutInterval: 30, maxRetries: 1)
    public static let sharedNoRetry = URLSessionHTTPClient(timeoutInterval: 30, maxRetries: 0)

    private let lock = NSLock()
    private var session: URLSession
    private var lastActivityAt: Date?
    private let timeoutInterval: TimeInterval
    private let maxRetries: Int
    /// Idle sockets older than 45s are frequently silently dropped by edge proxies (e.g. Cloudflare/OpenRouter).
    /// Proactively recycling the pooled session prevents 20-30s hangs on half-closed keep-alive sockets.
    private let idleSessionRecycleInterval: TimeInterval

    public init(
        timeoutInterval: TimeInterval = 30,
        maxRetries: Int = 1,
        idleSessionRecycleInterval: TimeInterval = 45
    ) {
        self.timeoutInterval = timeoutInterval
        self.maxRetries = maxRetries
        self.idleSessionRecycleInterval = idleSessionRecycleInterval
        self.session = URLSession(configuration: Self.makeConfiguration(timeoutInterval: timeoutInterval))
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    private static func makeConfiguration(timeoutInterval: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        // Keep session-level timeout >= 30s so individual URLRequest.timeoutInterval values take effect cleanly
        // without prematurely aborting longer multimodal calls on the shared client.
        config.timeoutIntervalForRequest = max(timeoutInterval, 30)
        config.timeoutIntervalForResource = max(timeoutInterval + 20, 60)
        config.waitsForConnectivity = false
        config.httpShouldUsePipelining = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return config
    }

    private func acquireSession(forceFresh: Bool) -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let isIdleStale = lastActivityAt.map { now.timeIntervalSince($0) >= idleSessionRecycleInterval } ?? false
        if forceFresh || isIdleStale {
            let old = session
            session = URLSession(configuration: Self.makeConfiguration(timeoutInterval: timeoutInterval))
            old.finishTasksAndInvalidate()
        }
        lastActivityAt = now
        return session
    }

    private func markSessionUnhealthy() {
        lock.lock()
        defer { lock.unlock() }
        let old = session
        session = URLSession(configuration: Self.makeConfiguration(timeoutInterval: timeoutInterval))
        lastActivityAt = Date()
        old.finishTasksAndInvalidate()
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        var lastError: Error?
        // URLRequest(url:) defaults to 60s; honor explicit shorter timeouts (< 60s) or fall back to client timeoutInterval.
        let effectiveTimeout = (request.timeoutInterval > 0 && request.timeoutInterval < 60)
            ? request.timeoutInterval
            : timeoutInterval

        for attempt in 0...maxRetries {
            if Task.isCancelled {
                throw CancellationError()
            }

            var attemptRequest = request
            attemptRequest.timeoutInterval = effectiveTimeout
            // Disable HTTP/3 QUIC for large multimodal POST payloads to avoid macOS -1005 drops
            attemptRequest.assumesHTTP3Capable = false
            if attempt > 0 {
                attemptRequest.setValue("close", forHTTPHeaderField: "Connection")
            }

            do {
                let trace = CommandTiming.current
                trace?.request(bytes: attemptRequest.httpBody?.count ?? 0, retry: attempt > 0)
                let finish = trace?.begin(.http)
                defer { finish?() }
                let (data, response): (Data, URLResponse)
                if attempt == 0 {
                    let activeSession = acquireSession(forceFresh: false)
                    (data, response) = try await activeSession.data(for: attemptRequest)
                } else {
                    // Use a fresh ephemeral session on retry so we never reuse a half-closed socket
                    let retrySession = URLSession(configuration: Self.makeConfiguration(timeoutInterval: effectiveTimeout))
                    defer { retrySession.finishTasksAndInvalidate() }
                    (data, response) = try await retrySession.data(for: attemptRequest)
                }

                trace?.received(data.count)
                if let http = response as? HTTPURLResponse,
                   Self.isTransientHTTPStatus(http.statusCode),
                   attempt < maxRetries {
                    let backoffNanos = UInt64((0.4 * pow(2.0, Double(attempt))) * 1_000_000_000)
                    try await Task.sleep(nanoseconds: backoffNanos)
                    continue
                }

                return (data, response)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    throw CancellationError()
                }

                lastError = error
                if Self.isTransientNetworkError(error) {
                    markSessionUnhealthy()
                    if attempt < maxRetries {
                        let backoffNanos = UInt64((0.35 * pow(2.0, Double(attempt))) * 1_000_000_000)
                        try await Task.sleep(nanoseconds: backoffNanos)
                        continue
                    }
                }
                throw DecisionProviderError.networkError(error.localizedDescription)
            }
        }

        throw DecisionProviderError.networkError(lastError?.localizedDescription ?? "Unknown network error.")
    }

    public static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut,
             .networkConnectionLost,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    public static func isTransientHTTPStatus(_ statusCode: Int) -> Bool {
        [502, 503, 504].contains(statusCode)
    }
}

public protocol DecisionModelProvider: Sendable {
    var kind: ModelProviderKind { get }
    var modelName: String { get }
    func decideNextAction(request: DecisionRequest) async throws -> AgentDecision
}
