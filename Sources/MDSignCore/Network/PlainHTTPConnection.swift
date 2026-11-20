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

    static func perform(_ request: HTTPRequest, maxBodySize: Int) async throws -> RawHTTPResponse {
        guard let host = request.url.host(percentEncoded: false), !host.isEmpty,
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: request.url.port ?? 80)) else {
            throw HTTPClientError.invalidResponse
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try await connect(connection)
            try await send(connection, serialize(request, host: host))
            var reader = Reader(connection: connection)
            return try await readResponse(&reader, maxBodySize: maxBodySize)
        } onCancel: {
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
        var head = "\(request.method) \(path) HTTP/1.1\r\nHost: \(hostHeader)\r\nUser-Agent: MDSign\r\nConnection: close\r\n"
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
        let head = try await reader.readHead()
        guard let text = String(data: head, encoding: .isoLatin1) else { throw HTTPClientError.malformedResponse }
        var lines = text.components(separatedBy: "\r\n")
        let statusParts = lines.removeFirst().split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."), statusParts[1].count == 3,
              let status = Int(statusParts[1]), (100...599).contains(status) else { throw HTTPClientError.malformedResponse }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw HTTPClientError.malformedResponse }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }

        if status < 200 || status == 204 || status == 304 { return RawHTTPResponse(status: status, headers: headers, body: Data()) }

        let body: Data
        if let encoding = headers["transfer-encoding"]?.lowercased(), encoding.contains("chunked") {
            body = try await readChunked(&reader, maxBodySize: maxBodySize)
        } else if let length = headers["content-length"] {
            guard let count = Int(length), count >= 0 else { throw HTTPClientError.malformedResponse }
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
            guard !sizeText.isEmpty, sizeText.count <= 8, let size = Int(sizeText, radix: 16) else {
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
            let chunk = try await PlainHTTPConnection.receive(connection)
            guard let chunk else { eof = true; return false }
            if chunk.isEmpty { return try await fill() }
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

    private static func connect(_ connection: NWConnection) async throws {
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
            connection.start(queue: DispatchQueue(label: "PlainHTTPConnection"))
        }
    }

    private static func send(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Next chunk of bytes; nil at end of stream.
    fileprivate static func receive(_ connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if isComplete { continuation.resume(returning: nil) }
                else { continuation.resume(returning: Data()) }
            }
        }
    }
}
