import Foundation

/// What every network client here shares about retrying: which replies and errors are worth another try, and how
/// long to wait before it.
enum HTTPRetry {
    static let retriedStatuses: Set<Int> = [429, 500, 502, 503, 504]
    static let retriedErrors: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        .notConnectedToInternet,
    ]

    /// The seconds a reply's `Retry-After` header asks for, when it holds a finite number that isn't negative.
    static func retryAfter(_ response: HTTPURLResponse) -> Double? {
        response.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) }
            .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// How long to wait after failed attempt number `attempt` (counting from 1). A server's `Retry-After` wins over
    /// the doubling backoff, and both are capped. `jitter` stretches the wait by that fraction.
    static func delay(attempt: Int, retryAfter: Double?, maxBackoff: Double, maxRetryAfter: Double, jitter: Double)
        -> Double
    {
        min(maxRetryAfter, retryAfter ?? min(maxBackoff, pow(2, Double(attempt - 1)))) * (1 + jitter)
    }
}
