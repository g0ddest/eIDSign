import Foundation
import Testing
@testable import EIDSignCore

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); defer { lock.unlock() }; value = true }
}

struct HTTPClientTests {
    typealias Step = ScriptedServer.Step

    static func text(_ raw: Data) -> String { String(decoding: raw, as: UTF8.self) }

    static func get(_ url: URL, timeout: TimeInterval = 5) -> HTTPRequest { HTTPRequest(url: url, timeout: timeout) }

    @Test func plainHTTPContentLengthBodyAndRequestShape() async throws {
        let server = try await ScriptedServer { _, _ in ScriptedServer.response(headers: ["Content-Type: text/x-test"], body: Data("hello".utf8)) }
        defer { server.stop() }
        let url = URL(string: "http://127.0.0.1:\(server.port)/a/b?x=1&y=2")!
        let response = try await URLSessionHTTPClient().send(HTTPRequest(
            url: url, method: "POST", body: Data([1, 2, 3]), contentType: "application/octet-stream"))
        #expect(response.status == 200)
        #expect(response.body == Data("hello".utf8))
        #expect(response.contentType == "text/x-test")
        // The request line reached the server over plain http (no scheme upgrade).
        let raw = Self.text(server.requests[0])
        #expect(raw.hasPrefix("POST /a/b?x=1&y=2 HTTP/1.1\r\n"))
        #expect(raw.contains("Host: 127.0.0.1:\(server.port)\r\n"))
        #expect(raw.contains("User-Agent: eIDSign\r\n"))
        #expect(raw.contains("Connection: close\r\n"))
        #expect(raw.contains("Content-Type: application/octet-stream\r\n"))
        #expect(raw.contains("Content-Length: 3\r\n"))
    }

    @Test func emptyPostSendsContentLengthZero() async throws {
        let server = try await ScriptedServer { _, _ in ScriptedServer.response() }
        defer { server.stop() }
        _ = try await URLSessionHTTPClient().send(HTTPRequest(url: server.url, method: "POST"))
        #expect(Self.text(server.requests[0]).contains("Content-Length: 0\r\n"))
    }

    @Test func chunkedBodyWithExtensionsAndTrailer() async throws {
        let server = try await ScriptedServer { _, _ in
            let head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            let chunks = "5;ext=1\r\nhello\r\n1\r\n \r\n5\r\nworld\r\n0\r\nX-Trailer: yes\r\n\r\n"
            return [.send(Data(head.utf8)), .send(Data(chunks.prefix(10).utf8)), .wait(0.05),
                    .send(Data(chunks.dropFirst(10).utf8)), .close]
        }
        defer { server.stop() }
        let response = try await URLSessionHTTPClient().send(Self.get(server.url))
        #expect(response.body == Data("hello world".utf8))
    }

    @Test func closeDelimitedBody() async throws {
        let server = try await ScriptedServer { _, _ in ScriptedServer.response(body: Data("until close".utf8), contentLength: false) }
        defer { server.stop() }
        let response = try await URLSessionHTTPClient().send(Self.get(server.url))
        #expect(response.body == Data("until close".utf8))
    }

    @Test func oversizedContentLengthRejectedWithoutReadingBody() async throws {
        // Only the header is ever sent; the client must reject on the header alone (no hang until the deadline).
        let server = try await ScriptedServer { _, _ in
            [.send(Data("HTTP/1.1 200 OK\r\nContent-Length: \(10 * 1024 * 1024 + 1)\r\n\r\n".utf8)), .wait(10)]
        }
        defer { server.stop() }
        let started = Date()
        await #expect(throws: HTTPClientError.responseTooLarge) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func oversizedChunkedStreamAbortedAtCap() async throws {
        let server = try await ScriptedServer { _, _ in
            let chunk = Data(String(format: "%x\r\n", 1024 * 1024).utf8) + Data(count: 1024 * 1024) + Data("\r\n".utf8)
            return [.send(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))]
                + Array(repeating: Step.send(chunk), count: 11) + [.close]
        }
        defer { server.stop() }
        await #expect(throws: HTTPClientError.responseTooLarge) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
    }

    @Test func totalDeadlineFiresOnSlowDrip() async throws {
        // Each byte arrives well inside any idle timeout, so only a total deadline can stop this call.
        let server = try await ScriptedServer { _, _ in
            [.send(Data("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n".utf8))]
                + (0..<40).flatMap { _ in [Step.wait(0.3), Step.send(Data([0x41]))] }
        }
        defer { server.stop() }
        let started = Date()
        do {
            _ = try await URLSessionHTTPClient().send(Self.get(server.url, timeout: 1))
            Issue.record("expected a timeout")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func malformedResponsesAreTypedErrors() async throws {
        let bodies = ["garbage\r\n\r\n", "HTTP/1.1 abc OK\r\n\r\n", "HTTP/1.1 200 OK\r\nbroken header\r\n\r\n",
                      "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort",
                      "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"]
        for body in bodies {
            let server = try await ScriptedServer { _, _ in [.send(Data(body.utf8)), .close] }
            defer { server.stop() }
            await #expect(throws: HTTPClientError.malformedResponse) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
        }
    }

    @Test func negativeOrSignedChunkSizeIsMalformedNotATrap() async throws {
        for size in ["-1", "-FFFFFFF", "+5", "0x5", ""] {
            let server = try await ScriptedServer { _, _ in
                [.send(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n\(size)\r\nhello\r\n0\r\n\r\n".utf8)), .close]
            }
            defer { server.stop() }
            await #expect(throws: HTTPClientError.malformedResponse) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
        }
    }

    @Test func signedContentLengthIsMalformed() async throws {
        for length in ["+2", "-1", " 2x", "0x2"] {
            let server = try await ScriptedServer { _, _ in [.send(Data("HTTP/1.1 200 OK\r\nContent-Length: \(length)\r\n\r\nab".utf8)), .close] }
            defer { server.stop() }
            await #expect(throws: HTTPClientError.malformedResponse) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
        }
    }

    @Test func interimResponsesAreSkipped() async throws {
        let server = try await ScriptedServer { _, _ in
            [.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))] + ScriptedServer.response(body: Data("ok".utf8))
        }
        defer { server.stop() }
        let response = try await URLSessionHTTPClient().send(Self.get(server.url))
        #expect(response.status == 200)
        #expect(response.body == Data("ok".utf8))
    }

    @Test func alreadyCancelledCallReturnsPromptly() async throws {
        let server = try await ScriptedServer { _, _ in [.wait(30)] }
        defer { server.stop() }
        let finished = Flag()
        let url = server.url
        let task = Task {
            while !Task.isCancelled { await Task.yield() }      // guarantee: send starts already cancelled
            _ = try? await URLSessionHTTPClient().send(HTTPRequest(url: url, timeout: 3))
            finished.set()
        }
        task.cancel()
        for _ in 0..<60 where !finished.isSet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished.isSet)
    }

    @Test func manyCloseDelimitedBodiesAllReadToEOF() async throws {
        // The last bytes and the end of the stream may arrive in one receive completion.
        let server = try await ScriptedServer { _, _ in ScriptedServer.response(body: Data("x".utf8), contentLength: false) }
        defer { server.stop() }
        let client = URLSessionHTTPClient()
        for _ in 0..<100 {
            #expect(try await client.send(Self.get(server.url)).body == Data("x".utf8))
        }
    }

    @Test func connectionRefusedIsATransportError() async throws {
        let server = try await ScriptedServer { _, _ in [.close] }
        let url = server.url
        server.stop()
        try await Task.sleep(for: .milliseconds(100))
        do {
            _ = try await URLSessionHTTPClient().send(Self.get(url))
            Issue.record("expected failure")
        } catch {
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test func redirect307KeepsMethodAndBody() async throws {
        let target = try await ScriptedServer { _, _ in ScriptedServer.response(body: Data("final".utf8)) }
        defer { target.stop() }
        let first = try await ScriptedServer { _, _ in
            ScriptedServer.response(status: "307 Temporary Redirect", headers: ["Location: http://127.0.0.1:\(target.port)/next"])
        }
        defer { first.stop() }
        let response = try await URLSessionHTTPClient().send(HTTPRequest(
            url: first.url, method: "POST", body: Data([9, 9]), contentType: "application/x-test"))
        #expect(response.body == Data("final".utf8))
        let raw = Self.text(target.requests[0])
        #expect(raw.hasPrefix("POST /next HTTP/1.1\r\n"))
        #expect(raw.contains("Content-Type: application/x-test\r\n") && raw.contains("Content-Length: 2\r\n"))
    }

    @Test func redirect302TurnsPostIntoGet() async throws {
        let target = try await ScriptedServer { _, _ in ScriptedServer.response(body: Data("final".utf8)) }
        defer { target.stop() }
        let first = try await ScriptedServer { _, _ in
            ScriptedServer.response(status: "302 Found", headers: ["Location: /relative", "Location-Ignored: 1"])
        }
        defer { first.stop() }
        // Relative Location stays on the first server; chain onward through an absolute one.
        let chain = try await ScriptedServer { raw, _ in
            Self.text(raw).hasPrefix("GET /relative") ?
                ScriptedServer.response(status: "302 Found", headers: ["Location: http://127.0.0.1:\(target.port)/done"]) :
                ScriptedServer.response(status: "302 Found", headers: ["Location: /relative"])
        }
        defer { chain.stop() }
        let response = try await URLSessionHTTPClient().send(HTTPRequest(
            url: chain.url, method: "POST", body: Data([1]), contentType: "application/x-test"))
        #expect(response.body == Data("final".utf8))
        let raw = Self.text(target.requests[0])
        #expect(raw.hasPrefix("GET /done HTTP/1.1\r\n"))
        #expect(!raw.contains("Content-Length") && !raw.contains("Content-Type"))
    }

    @Test func tooManyRedirects() async throws {
        let server = try await ScriptedServer { _, _ in ScriptedServer.response(status: "302 Found", headers: ["Location: /again"]) }
        defer { server.stop() }
        await #expect(throws: HTTPClientError.tooManyRedirects) { try await URLSessionHTTPClient().send(Self.get(server.url)) }
        #expect(server.requests.count == 4)           // original + 3 redirects
    }

    @Test func unsupportedSchemeRejected() async throws {
        await #expect(throws: HTTPClientError.unsupportedScheme) {
            try await URLSessionHTTPClient().send(Self.get(URL(string: "ftp://127.0.0.1/x")!))
        }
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
