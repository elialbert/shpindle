// Purpose: Injectable HTTP transport abstraction and typed errors for the
// shpindex ink sync client (task 0023 §4, sync-protocol.md §7.2–§7.4, §9).
//
// @coordinates-with: ShpindexInkWireDTOs.swift, ShpindexInkSyncClient.swift

import Foundation

/// Value-type HTTP request sent by `ShpindexInkSyncClient`.
struct ShpindexHTTPRequest: Sendable, Equatable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?

    init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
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

/// Pluggable HTTP transport for production (`URLSession`) and mocked unit tests.
protocol ShpindexHTTPTransport: Sendable {
    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse
}

/// Production `URLSession`-backed implementation of `ShpindexHTTPTransport`.
final class URLSessionShpindexTransport: ShpindexHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await session.data(for: urlRequest, delegate: ShpindexRedirectPolicy())
        guard let http = response as? HTTPURLResponse else {
            throw ShpindexSyncError.invalidHTTPResponse
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return ShpindexHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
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
        case .httpError(let statusCode, let message):
            return "Sync server error (\(statusCode)): \(message)"
        case .decodingError(let detail):
            return "Failed to decode sync response: \(detail)"
        case .recoveryLoopExceeded:
            return "Sync recovery exceeded the maximum retry limit."
        }
    }
}
