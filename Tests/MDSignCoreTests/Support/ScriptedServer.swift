import Foundation
import Network

/// In-process loopback TCP server: reads one HTTP request per connection, records its raw bytes and plays back
/// the scripted steps chosen by `script`.
final class ScriptedServer: @unchecked Sendable {
    enum Step: Sendable {
        case send(Data)
        case wait(TimeInterval)
        case close
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ScriptedServer")
    private let recorder: Recorder
    let port: UInt16

    /// Raw bytes (request line, headers, body) of every request received so far.
    var requests: [Data] { recorder.all }
    var url: URL { URL(string: "http://127.0.0.1:\(port)/")! }

    init(script: @escaping @Sendable (_ rawRequest: Data, _ port: UInt16) -> [Step]) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let recorder = Recorder()
        let queue = self.queue
        let box = PortBox()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Exchange(connection: connection, queue: queue, box: box, recorder: recorder, script: script).readRequest()
        }
        port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = PortBox()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready where once.claim():
                    box.port = listener.port!.rawValue
                    continuation.resume(returning: box.port)
                case .failed(let error) where once.claim(): continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        self.recorder = recorder
    }

    func stop() { listener.cancel() }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        var all: [Data] { lock.lock(); defer { lock.unlock() }; return items }
        func add(_ data: Data) { lock.lock(); defer { lock.unlock() }; items.append(data) }
    }

    /// One accepted connection: collects a full request, then plays the script.
    private final class Exchange: @unchecked Sendable {
        let connection: NWConnection
        let queue: DispatchQueue
        let box: PortBox
        let recorder: Recorder
        let script: @Sendable (Data, UInt16) -> [Step]
        var buffer = Data()

        init(connection: NWConnection, queue: DispatchQueue, box: PortBox, recorder: Recorder,
             script: @escaping @Sendable (Data, UInt16) -> [Step]) {
            self.connection = connection; self.queue = queue; self.box = box; self.recorder = recorder; self.script = script
        }

        func readRequest() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data { self.buffer.append(data) }
                if let range = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: self.buffer[..<range.lowerBound], as: UTF8.self).lowercased()
                    let length = head.components(separatedBy: "\r\n")
                        .first { $0.hasPrefix("content-length:") }
                        .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                    if self.buffer.count - range.upperBound >= length {
                        self.recorder.add(self.buffer)
                        ScriptedServer.play(self.script(self.buffer, self.box.port), on: self.connection, queue: self.queue)
                        return
                    }
                }
                if error != nil || isComplete { self.connection.cancel() } else { self.readRequest() }
            }
        }
    }

    private final class PortBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var port: UInt16 = 0
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; defer { done = true }; return !done }
    }

    private static func play(_ steps: [Step], on connection: NWConnection, queue: DispatchQueue) {
        guard let step = steps.first else { connection.cancel(); return }
        let rest = Array(steps.dropFirst())
        switch step {
        case .send(let data):
            connection.send(content: data, completion: .contentProcessed { error in
                if error == nil { play(rest, on: connection, queue: queue) } else { connection.cancel() }
            })
        case .wait(let seconds):
            queue.asyncAfter(deadline: .now() + seconds) { play(rest, on: connection, queue: queue) }
        case .close:
            connection.cancel()
        }
    }

    // MARK: Helpers for scripts

    static func response(status: String = "200 OK", headers: [String] = [], body: Data = Data(), contentLength: Bool = true) -> [Step] {
        var head = "HTTP/1.1 \(status)\r\n" + headers.map { $0 + "\r\n" }.joined()
        if contentLength { head += "Content-Length: \(body.count)\r\n" }
        return [.send(Data((head + "\r\n").utf8) + body), .close]
    }
}
