import Foundation
import Network
import Testing
@testable import MDSignCore

/// Loopback HTTP server that announces a 200 response and then drips one body byte every `interval`.
final class DripServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "DripServer")
    let port: UInt16

    init(interval: TimeInterval) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n".utf8), completion: .idempotent)
                @Sendable func drip() {
                    queue.asyncAfter(deadline: .now() + interval) {
                        connection.send(content: Data([0x41]), completion: .contentProcessed { error in
                            if error == nil { drip() } else { connection.cancel() }
                        })
                    }
                }
                drip()
            }
        }
        let port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Mutex()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready where resumed.once(): continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error) where resumed.once(): continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        self.port = port
    }

    func stop() { listener.cancel() }

    private final class Mutex: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func once() -> Bool { lock.lock(); defer { lock.unlock() }; defer { done = true }; return !done }
    }
}

struct HTTPClientTests {
    @Test func totalDeadlineFiresOnSlowDrip() async throws {
        // Each byte arrives well inside the 1 s idle timeout, so only a total deadline can stop this call.
        let server = try await DripServer(interval: 0.3)
        defer { server.stop() }
        let started = Date()
        let request = HTTPRequest(url: URL(string: "http://127.0.0.1:\(server.port)/")!, timeout: 1)
        do {
            _ = try await URLSessionHTTPClient().send(request)
            Issue.record("expected a timeout")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test(.enabled(if: TestEnv.integration)) func localOCSPAnswersTwiceInARow() async throws {
        let http = URLSessionHTTPClient()
        let url = URL(string: "http://127.0.0.1:18082/")!
        let body = try TestEnv.net("ocsp-request.der")
        for _ in 0..<2 {
            let response = try await http.send(HTTPRequest(
                url: url, method: "POST", body: body, contentType: "application/ocsp-request"))
            #expect(response.status == 200)
            #expect(response.body.first == 0x30)           // DER SEQUENCE (OCSPResponse)
            #expect(response.body.count > 10)
        }
    }
}
