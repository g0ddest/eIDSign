import Foundation

public struct HTTPRequest: Sendable {
    public var url: URL
    public var method: String
    public var body: Data?
    public var contentType: String?
    public var timeout: TimeInterval

    public init(url: URL, method: String = "GET", body: Data? = nil, contentType: String? = nil, timeout: TimeInterval = 15) {
        self.url = url
        self.method = method
        self.body = body
        self.contentType = contentType
        self.timeout = timeout
    }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    public let contentType: String?

    public init(status: Int, body: Data, contentType: String? = nil) {
        self.status = status
        self.body = body
        self.contentType = contentType
    }
}

public enum HTTPClientError: Error, Equatable {
    case invalidResponse
    case responseTooLarge
}

public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Plain URLSession transport: ephemeral session (no cookies, no cache), per-request timeout,
/// response body capped at `maxBodySize`.
public struct URLSessionHTTPClient: HTTPClient {
    /// TSA / OCSP / CRL replies are small; larger bodies are rejected.
    static let maxBodySize = 10 * 1024 * 1024

    private let session: URLSession

    public init() {
        self.init(configuration: .ephemeral)
    }

    init(configuration: URLSessionConfiguration) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 60     // hard upper bound; request.timeout is the per-call total
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        if let contentType = request.contentType { urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type") }

        // `timeoutInterval` is only an idle timeout, so the total time per call is enforced by racing a deadline.
        let timeout = request.timeout
        let prepared = urlRequest
        return try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
            group.addTask { try await self.fetch(prepared) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func fetch(_ urlRequest: URLRequest) async throws -> HTTPResponse {
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw HTTPClientError.invalidResponse }
        if http.expectedContentLength > Int64(Self.maxBodySize) { throw HTTPClientError.responseTooLarge }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > Self.maxBodySize { throw HTTPClientError.responseTooLarge }
        }
        return HTTPResponse(status: http.statusCode, body: body, contentType: http.value(forHTTPHeaderField: "Content-Type"))
    }
}
