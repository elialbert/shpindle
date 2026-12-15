// Purpose: Injectable HTTP transport abstraction and typed errors for the
// shpindex ink sync client (task 0023 §4, sync-protocol.md §7.2–§7.4, §9).
//
// @coordinates-with: ShpindexInkWireDTOs.swift, ShpindexInkSyncClient.swift

import Foundation

/// Task 0218: how long a Shpindex request may wait for the server before it fails.
/// The server is reachable only over Tailscale, so an off-tailnet phone used to wait out
/// URLSession's 60 s default on every request; sync now fails fast and retries later.
enum ShpindexHTTPTimeout {
    /// Every sync, account, library and diagnostics request (seconds without data).
    static let request: TimeInterval = 15
    /// Book upload requests: the final chunk is re-hashed, and a Kindle file converted,
    /// before the server answers.
    static let upload: TimeInterval = 300
}

/// Value-type HTTP request sent by `ShpindexInkSyncClient`.
struct ShpindexHTTPRequest: Sendable, Equatable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
    /// Nil: `ShpindexHTTPTimeout.request`.
    let timeout: TimeInterval?

    init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

/// Value-type HTTP response returned by `ShpindexHTTPTransport`.
struct ShpindexHTTPResponse: Sendable, Equatable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

extension ShpindexHTTPResponse {
    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    func failure(message: String, now: Date = Date()) -> ShpindexSyncError {
        if statusCode == 429 || statusCode == 503,
           let raw = header("Retry-After") {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let seconds = Int64(value), seconds >= 0 {
                return .retryAfter(statusCode: statusCode, delay: .seconds(seconds))
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
                formatter.dateFormat = format
                if let date = formatter.date(from: value) {
                    return .retryAfter(statusCode: statusCode, delay: .seconds(max(0, date.timeIntervalSince(now))))
                }
            }
        }
        return .httpError(statusCode: statusCode, message: message)
    }
}

enum ShpindexStreamEvent: Sendable {
    case response(ShpindexHTTPResponse)
    case bytes(Data)
}

typealias ShpindexStreamReceiver = @MainActor @Sendable (ShpindexStreamEvent) async throws -> Void

/// Pluggable HTTP transport for production (`URLSession`) and mocked unit tests.
protocol ShpindexHTTPTransport: Sendable {
    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse
    func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws
}

extension ShpindexHTTPTransport {
    func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws {
        let response = try await send(request)
        try await receive(.response(response))
        if !response.body.isEmpty { try await receive(.bytes(response.body)) }
    }
}

/// Production `URLSession`-backed implementation of `ShpindexHTTPTransport`.
final class URLSessionShpindexTransport: ShpindexHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = URLSessionShpindexTransport.makeSession()) {
        self.session = session
    }

    /// Ephemeral, with the sync timeout, and failing at once when there is no route
    /// (no `waitsForConnectivity`): the coordinator retries on its own triggers.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = ShpindexHTTPTimeout.request
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        let (data, response) = try await session.data(for: Self.urlRequest(request), delegate: ShpindexRedirectPolicy())
        return try httpResponse(response, body: data)
    }

    func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws {
        let (bytes, response) = try await session.bytes(for: Self.urlRequest(request), delegate: ShpindexRedirectPolicy())
        defer { bytes.task.cancel() }
        try await receive(.response(httpResponse(response)))

        let chunkSize = 64 * 1024
        var buffer = Data()
        buffer.reserveCapacity(chunkSize)
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == chunkSize {
                    try await receive(.bytes(buffer))
                    buffer.removeAll(keepingCapacity: true)
                }
            }
        } catch let error as URLError {
            if !buffer.isEmpty, !Task.isCancelled { try await receive(.bytes(buffer)) }
            throw error
        }
        if !buffer.isEmpty { try await receive(.bytes(buffer)) }
    }

    static func urlRequest(_ request: ShpindexHTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(
            url: request.url, cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: request.timeout ?? ShpindexHTTPTimeout.request
        )
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        return urlRequest
    }

    private func httpResponse(_ response: URLResponse, body: Data = Data()) throws -> ShpindexHTTPResponse {
        guard let http = response as? HTTPURLResponse else {
            throw ShpindexSyncError.invalidHTTPResponse
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return ShpindexHTTPResponse(statusCode: http.statusCode, headers: headers, body: body)
    }
}

/// Credentials and bearer tokens are scoped to the configured server.
private final class ShpindexRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// `410 cursor_expired` reasons defined in sync-protocol.md §7.2, §7.3, §7.4, §9.
enum ShpindexCursorExpiredReason: String, Sendable, Equatable, Codable {
    case pruned
    case tenantChanged = "tenant_changed"
    case epochChanged = "epoch_changed"
    case tenantAndEpochChanged = "tenant_and_epoch_changed"
    case teamChanged = "team_changed"
}

/// Typed errors emitted by the shpindex ink sync client.
enum ShpindexSyncError: Error, Sendable, Equatable {
    case invalidURL(String)
    case invalidHTTPResponse
    case unauthorized
    case cursorExpired(ShpindexCursorExpiredReason)
    case httpError(statusCode: Int, message: String)
    case retryAfter(statusCode: Int, delay: Duration)
    case decodingError(String)
    case recoveryLoopExceeded

    var userMessage: String {
        switch self {
        case .invalidURL:
            return "Invalid sync server URL."
        case .invalidHTTPResponse:
            return "Received an invalid response from the sync server."
        case .unauthorized:
            return "Sync authorization failed. Please sign in again."
        case .cursorExpired(let reason):
            return "Sync cursor expired (\(reason.rawValue)); full resync required."
        case .retryAfter(let statusCode, _):
            return "Sync server error (\(statusCode)). Try again later."
        case .httpError(let statusCode, let message):
            return "Sync server error (\(statusCode)): \(message)"
        case .decodingError(let detail):
            return "Failed to decode sync response: \(detail)"
        case .recoveryLoopExceeded:
            return "Sync recovery exceeded the maximum retry limit."
        }
    }
}

extension Error {
    /// Task 0218: the request never got an answer from the server: no network, no
    /// route (off the tailnet), DNS, or the sync timeout. A later pass may succeed.
    var isShpindexUnreachable: Bool {
        guard let error = self as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed, .internationalRoamingOff,
             .dataNotAllowed, .callIsActive:
            return true
        default:
            return false
        }
    }

    /// Task 0145: what sync logs may say about a failure. Server error bodies
    /// (`httpError.message`, decode details) can hold server text, so only the
    /// status code or the case name is logged.
    var shpindexLogSummary: String {
        if let error = self as? URLError { return "network(\(shpindexNetworkName(error.code)))" }
        guard let error = self as? ShpindexSyncError else { return String(describing: type(of: self)) }
        switch error {
        case .httpError(let status, _): return "httpError(\(status))"
        case .retryAfter(let status, _): return "retryAfter(\(status))"
        case .decodingError: return "decodingError"
        case .invalidURL: return "invalidURL"
        case .invalidHTTPResponse: return "invalidHTTPResponse"
        case .unauthorized: return "unauthorized"
        case .cursorExpired(let reason): return "cursorExpired(\(reason.rawValue))"
        case .recoveryLoopExceeded: return "recoveryLoopExceeded"
        }
    }
}

private func shpindexNetworkName(_ code: URLError.Code) -> String {
    switch code {
    case .timedOut: "timedOut"
    case .cannotFindHost: "cannotFindHost"
    case .cannotConnectToHost: "cannotConnectToHost"
    case .networkConnectionLost: "networkConnectionLost"
    case .notConnectedToInternet: "notConnectedToInternet"
    case .dnsLookupFailed: "dnsLookupFailed"
    case .secureConnectionFailed: "secureConnectionFailed"
    case .cancelled: "cancelled"
    default: "\(code.rawValue)"
    }
}
