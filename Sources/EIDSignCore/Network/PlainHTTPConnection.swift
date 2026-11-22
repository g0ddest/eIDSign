import Foundation
import Network

/// Parsed HTTP response (internal): header names are lowercased.
struct RawHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

/// Minimal HTTP/1.1 client over plain TCP (Network.framework), used for `http://` URLs because URLSession
/// silently upgrades some hosts (HSTS) to https. One request per connection (`Connection: close`).
/// The caller enforces the total deadline by cancelling the task; every exit path cancels the connection.
enum PlainHTTPConnection {
    static let maxHeaderSize = 64 * 1024
    private static let maxLineSize = 4096
    private static let maxInterimResponses = 8

    private static func isASCIIDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        isASCIIDigit(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    static func perform(_ request: HTTPRequest, maxBodySize: Int) async throws -> RawHTTPResponse {
        guard let host = request.url.host(percentEncoded: false), !host.isEmpty,
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: request.url.port ?? 80)) else {
            throw HTTPClientError.invalidResponse
        }
        try Task.checkCancellation()
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let gate = StartGate()
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try await connect(connection, gate: gate)
            try await send(connection, serialize(request, host: host))
            var reader = Reader(connection: connection)
            return try await readResponse(&reader, maxBodySize: maxBodySize)
        } onCancel: {
            gate.cancel()
            connection.cancel()
        }
    }

    // MARK: Request

    static func serialize(_ request: HTTPRequest, host: String) -> Data {
        var path = request.url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if let query = request.url.query(percentEncoded: true) { path += "?" + query }
        var hostHeader = host
        if let port = request.url.port, port != 80 { hostHeader += ":\(port)" }
        var head = "\(request.method) \(path) HTTP/1.1\r\nHost: \(hostHeader)\r\nUser-Agent: eIDSign\r\nConnection: close\r\n"
        if let contentType = request.contentType { head += "Content-Type: \(contentType)\r\n" }
        if let body = request.body {
            head += "Content-Length: \(body.count)\r\n"
        } else if request.method.uppercased() == "POST" || request.method.uppercased() == "PUT" {
            head += "Content-Length: 0\r\n"
        }
        head += "\r\n"
        return Data(head.utf8) + (request.body ?? Data())
    }

    // MARK: Response

    private static func readResponse(_ reader: inout Reader, maxBodySize: Int) async throws -> RawHTTPResponse {
        // Interim 1xx responses (RFC 9110 §15.2) precede the final one and are skipped; 101 is not interim.
        var lines: [String] = []
        var status = 0
        for _ in 0..<maxInterimResponses {
            let head = try await reader.readHead()
            guard let text = String(data: head, encoding: .isoLatin1) else { throw HTTPClientError.malformedResponse }
            lines = text.components(separatedBy: "\r\n")
            let statusParts = lines.removeFirst().split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."), statusParts[1].count == 3,
                  statusParts[1].utf8.allSatisfy(isASCIIDigit), let parsed = Int(statusParts[1]),
                  (100...599).contains(parsed) else { throw HTTPClientError.malformedResponse }
            status = parsed
            if !(100...199).contains(status) || status == 101 { break }
            status = 0
        }
        guard status != 0 else { throw HTTPClientError.malformedResponse }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw HTTPClientError.malformedResponse }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }

        if status == 101 || status == 204 || status == 304 { return RawHTTPResponse(status: status, headers: headers, body: Data()) }

        let body: Data
        if let encoding = headers["transfer-encoding"]?.lowercased(), encoding.contains("chunked") {
            body = try await readChunked(&reader, maxBodySize: maxBodySize)
        } else if let length = headers["content-length"] {
            guard !length.isEmpty, length.count <= 18, length.utf8.allSatisfy(isASCIIDigit), let count = Int(length) else {
                throw HTTPClientError.malformedResponse
            }
            if count > maxBodySize { throw HTTPClientError.responseTooLarge }
            body = try await reader.readExactly(count)
        } else {
            body = try await reader.readToEnd(limit: maxBodySize)
        }
        return RawHTTPResponse(status: status, headers: headers, body: body)
    }

    private static func readChunked(_ reader: inout Reader, maxBodySize: Int) async throws -> Data {
        var body = Data()
        while true {
            let line = try await reader.readLine(limit: maxLineSize)
            let sizeText = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespaces)
            guard !sizeText.isEmpty, sizeText.count <= 8, sizeText.utf8.allSatisfy(isASCIIHexDigit),
                  let size = Int(sizeText, radix: 16), size >= 0 else {
                throw HTTPClientError.malformedResponse
            }
            if size == 0 {
                while !(try await reader.readLine(limit: maxLineSize)).isEmpty {}      // trailers
                return body
            }
            if body.count + size > maxBodySize { throw HTTPClientError.responseTooLarge }
            body.append(try await reader.readExactly(size))
            guard try await reader.readLine(limit: maxLineSize).isEmpty else { throw HTTPClientError.malformedResponse }
        }
    }

    // MARK: Buffered reader

    private struct Reader {
        let connection: NWConnection
        var buffer = Data()
        var eof = false

        init(connection: NWConnection) { self.connection = connection }

        /// Reads more bytes into the buffer; false at end of stream.
        mutating func fill() async throws -> Bool {
            if eof { return false }
            let (chunk, isComplete) = try await PlainHTTPConnection.receive(connection)
            // The final bytes and the end of the stream can arrive in one completion; receiving again after
            // `isComplete` would fail with ENODATA instead of reporting EOF.
            if isComplete { eof = true }
            guard let chunk, !chunk.isEmpty else { return isComplete ? false : try await fill() }
            buffer.append(chunk)
            return true
        }

        mutating func readHead() async throws -> Data {
            let terminator = Data("\r\n\r\n".utf8)
            while true {
                if let range = buffer.range(of: terminator) {
                    let head = buffer[buffer.startIndex..<range.lowerBound]
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return Data(head)
                }
                if buffer.count > PlainHTTPConnection.maxHeaderSize { throw HTTPClientError.malformedResponse }
                guard try await fill() else { throw HTTPClientError.malformedResponse }
            }
        }

        /// A CRLF-terminated line without the terminator.
        mutating func readLine(limit: Int) async throws -> String {
            let terminator = Data("\r\n".utf8)
            while true {
                if let range = buffer.range(of: terminator) {
                    let line = buffer[buffer.startIndex..<range.lowerBound]
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return String(decoding: line, as: UTF8.self)
                }
                if buffer.count > limit { throw HTTPClientError.malformedResponse }
                guard try await fill() else { throw HTTPClientError.malformedResponse }
            }
        }

        mutating func readExactly(_ count: Int) async throws -> Data {
            guard count >= 0 else { throw HTTPClientError.malformedResponse }
            while buffer.count < count {
                guard try await fill() else { throw HTTPClientError.malformedResponse }     // truncated
            }
            let data = Data(buffer.prefix(count))
            buffer.removeFirst(count)
            return data
        }

        mutating func readToEnd(limit: Int) async throws -> Data {
            while try await fill() {
                if buffer.count > limit { throw HTTPClientError.responseTooLarge }
            }
            return buffer
        }
    }

    // MARK: Network.framework async wrappers

    /// Resumes a continuation at most once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; defer { done = true }; return !done }
    }

    /// Makes "cancelled" and "started" mutually exclusive: an NWConnection cancelled before `start()` never reports
    /// any state, so a call cancelled that early must not start the connection and wait for it.
    private final class StartGate: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        /// Starts the connection unless the call was already cancelled.
        func start(_ connection: NWConnection, queue: DispatchQueue) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return false }
            connection.start(queue: queue)
            return true
        }
    }

    private static func connect(_ connection: NWConnection, gate: StartGate) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error): if once.claim() { continuation.resume(throwing: error) }
                case .cancelled: if once.claim() { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            if !gate.start(connection, queue: DispatchQueue(label: "PlainHTTPConnection")), once.claim() {
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    private static func send(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Next chunk of bytes (if any) and whether the stream ended with it.
    fileprivate static func receive(_ connection: NWConnection) async throws -> (data: Data?, isComplete: Bool) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(data: Data?, isComplete: Bool), Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: (data, isComplete)) }
            }
        }
    }
}
