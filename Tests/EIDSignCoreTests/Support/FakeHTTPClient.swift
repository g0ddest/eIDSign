import Foundation
@testable import EIDSignCore

/// Test HTTP client: canned routes, a request journal, injectable transport failures and optional pass-through.
final class FakeHTTPClient: HTTPClient, @unchecked Sendable {
    typealias Route = (status: Int, body: Data)

    private let lock = NSLock()
    private var routes: [String: Route]
    private var remainingFailures: [String: Int]
    private var journal: [HTTPRequest] = []
    private let passthrough: HTTPClient?

    /// Routes are keyed by the full URL string or by "host:port/path" (path may be empty).
    init(_ routes: [String: Route] = [:], passthrough: HTTPClient? = nil, failures: [String: Int] = [:]) {
        self.routes = routes
        self.remainingFailures = failures
        self.passthrough = passthrough
    }

    convenience init(_ routes: [URL: Route], passthrough: HTTPClient? = nil, failures: [String: Int] = [:]) {
        self.init(Dictionary(uniqueKeysWithValues: routes.map { ($0.key.absoluteString, $0.value) }),
                  passthrough: passthrough, failures: failures)
    }

    /// Every request received so far, in order (including failed and passed-through ones).
    var requests: [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return journal
    }

    /// The local test PKI as served by `scripts/test-env.sh`: http://127.0.0.1:18081/<file> for every file in
    /// Fixtures/pki, and any request to the OCSP responder 127.0.0.1:18082 answered with the signer-rsa "good" response.
    /// The instance is mutable (`setRoute`) so a test can override a single route.
    static func pki() throws -> FakeHTTPClient {
        let directory = TestEnv.fixtures.appendingPathComponent("pki")
        var routes: [String: Route] = [:]
        for file in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() {
            var isDirectory: ObjCBool = false
            let url = directory.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            routes["http://127.0.0.1:18081/\(file)"] = (200, try Data(contentsOf: url))
        }
        routes["127.0.0.1:18082"] = (200, try TestEnv.net("ocsp-signer-rsa.der"))
        return FakeHTTPClient(routes)
    }

    func setRoute(_ key: String, _ route: Route) {
        lock.lock(); defer { lock.unlock() }
        routes[key] = route
    }

    static func hostPort(_ url: URL) -> String {
        let host = url.host ?? ""
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        enum Decision { case fail, route(Route), passthrough, notFound }
        let hostPort = Self.hostPort(request.url)
        let decision: Decision = {
            lock.lock(); defer { lock.unlock() }
            journal.append(request)
            if let left = remainingFailures[hostPort], left > 0 {
                remainingFailures[hostPort] = left - 1
                return .fail
            }
            let path = request.url.path
            let keys = [request.url.absoluteString, hostPort + path, hostPort + (path == "/" ? "" : path), hostPort + (path.isEmpty ? "/" : path)]
            if let route = keys.lazy.compactMap({ self.routes[$0] }).first { return .route(route) }
            return passthrough == nil ? .notFound : .passthrough
        }()
        switch decision {
        case .fail: throw URLError(.notConnectedToInternet)
        case .route(let route): return HTTPResponse(status: route.status, body: route.body, contentType: nil)
        case .passthrough: return try await passthrough!.send(request)
        case .notFound: return HTTPResponse(status: 404, body: Data(), contentType: nil)
        }
    }
}
