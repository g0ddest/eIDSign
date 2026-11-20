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
    case malformedResponse
    case responseTooLarge
    case unsupportedScheme
    case tooManyRedirects
}

public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// `http://` URLs use a minimal plain-TCP HTTP/1.1 client (URLSession would upgrade some hosts, e.g.
/// tsp.pki.gov.md, to https through HSTS and fail); `https://` URLs use an ephemeral URLSession (no cookies,
/// no cache). Redirects (at most 3) are followed here, so every hop is dispatched by its own scheme.
/// `request.timeout` is a TOTAL deadline per call; response bodies are capped at `maxBodySize`.
public struct URLSessionHTTPClient: HTTPClient {
    /// TSA / OCSP / CRL replies are small; larger bodies are rejected.
    static let maxBodySize = 10 * 1024 * 1024
    static let maxRedirects = 3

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
        // `timeoutInterval` is only an idle timeout, so the total time per call is enforced by racing a deadline.
        let timeout = request.timeout
        let raw = try await withThrowingTaskGroup(of: RawHTTPResponse.self) { group in
            group.addTask { try await self.followRedirects(request) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        return HTTPResponse(status: raw.status, body: raw.body, contentType: raw.headers["content-type"])
    }

    private func followRedirects(_ initial: HTTPRequest) async throws -> RawHTTPResponse {
        var request = initial
        for hop in 0...Self.maxRedirects {
            try Task.checkCancellation()
            let response = try await fetch(request)
            guard [301, 302, 303, 307, 308].contains(response.status), let location = response.headers["location"],
                  let next = URL(string: location, relativeTo: request.url)?.absoluteURL else { return response }
            if hop == Self.maxRedirects { throw HTTPClientError.tooManyRedirects }
            request.url = next
            if response.status == 303 || (response.status != 307 && response.status != 308 && request.method.uppercased() == "POST") {
                request.method = "GET"
                request.body = nil
                request.contentType = nil
            }
        }
        throw HTTPClientError.tooManyRedirects
    }

    private func fetch(_ request: HTTPRequest) async throws -> RawHTTPResponse {
        switch request.url.scheme?.lowercased() {
        case "http": return try await PlainHTTPConnection.perform(request, maxBodySize: Self.maxBodySize)
        case "https": return try await fetchWithURLSession(request)
        default: throw HTTPClientError.unsupportedScheme
        }
    }

    /// Returns redirect responses as they are (the caller follows them).
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func fetchWithURLSession(_ request: HTTPRequest) async throws -> RawHTTPResponse {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        if let contentType = request.contentType { urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type") }

        let (bytes, response) = try await session.bytes(for: urlRequest, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw HTTPClientError.invalidResponse }
        if http.expectedContentLength > Int64(Self.maxBodySize) { throw HTTPClientError.responseTooLarge }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > Self.maxBodySize { throw HTTPClientError.responseTooLarge }
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields { headers[String(describing: key).lowercased()] = String(describing: value) }
        return RawHTTPResponse(status: http.statusCode, headers: headers, body: body)
    }
}
