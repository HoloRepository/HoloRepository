import Foundation
import Synchronization
@testable import HoloRepository

/// A pretend HoloRepository server for the tests: it answers requests to `PretendServer.address` the way a
/// test tells it to, and remembers what was asked. Nothing goes over the network.
///
/// Only one test can use it at a time, so suites that use it are `.serialized`.
nonisolated final class PretendServer: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body = Data()
        /// How long the server takes to answer, in seconds.
        var delay = 0.0
        var contentType = "application/json"
        /// Set to drop the connection instead of answering, as when the network goes.
        var error: URLError.Code?

        static func json(_ text: String, status: Int = 200, delay: Double = 0) -> Reply {
            Reply(status: status, body: Data(text.utf8), delay: delay)
        }

        static func file(_ data: Data, status: Int = 200) -> Reply {
            Reply(status: status, body: data, contentType: "application/octet-stream")
        }

        static let notFound = Reply.json(#"{"detail": "Not Found"}"#, status: 404)

        /// No answer: the connection is lost after this long.
        static func dropped(delay: Double = 0) -> Reply {
            Reply(delay: delay, error: .networkConnectionLost)
        }
    }

    /// What a request asked for, with its body (URLSession hands bodies over as a stream).
    struct Request: Sendable {
        let method: String
        let url: URL
        let body: Data
    }

    /// This Mac, on a port nothing uses: if a request ever got past the pretend server, it would fail.
    static let address = URL(string: "http://127.0.0.1:59999")!

    private static let state = Mutex<(answer: (@Sendable (Request) -> Reply)?, requests: [Request])>((nil, []))

    /// Answers requests with `answer` while `body` runs, and returns the requests that came in. Requests made
    /// with `URLSession.shared` and with the app's own sessions (the upload's, the viewer's downloads) all come here.
    @MainActor @discardableResult
    static func run(_ answer: @escaping @Sendable (Request) -> Reply, _ body: () async throws -> Void) async throws -> [Request] {
        // One test at a time, whichever suite it is in.
        while busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiting.isEmpty { waiting.removeFirst().resume() }
        }
        URLProtocol.registerClass(PretendServer.self)
        ServerClient.testProtocols = [PretendServer.self]
        state.withLock { $0 = (answer, []) }
        defer {
            state.withLock { $0 = (nil, []) }
            ServerClient.testProtocols = []
            URLProtocol.unregisterClass(PretendServer.self)
        }
        try await body()
        return state.withLock { $0.requests }
    }

    @MainActor private static var busy = false
    @MainActor private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// The requests that have come in so far, while `run` is running.
    static var requests: [Request] { state.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == address.host() && request.url?.port == address.port
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let stopped = Mutex(false)

    override func startLoading() {
        let asked = Request(method: request.httpMethod ?? "GET", url: request.url!, body: Self.body(of: request))
        let answer = Self.state.withLock { state -> (@Sendable (Request) -> Reply)? in
            state.requests.append(asked)
            return state.answer
        }
        let reply = answer?(asked) ?? Reply(status: 500)
        if reply.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { self.send(reply, to: asked) }
        } else {
            send(reply, to: asked)
        }
    }

    private func send(_ reply: Reply, to asked: Request) {
        guard !stopped.withLock({ $0 }) else { return }
        if let code = reply.error {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let headers = ["Content-Type": reply.contentType, "Content-Length": String(reply.body.count)]
        let response = HTTPURLResponse(url: asked.url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// A value the pretend server's answers and a test can both read and change.
nonisolated final class Shared<Value: Sendable>: Sendable {
    private let lock: Mutex<Value>

    init(_ value: Value) { lock = Mutex(value) }

    var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

extension Shared where Value == Int {
    /// The value before adding one: 0 the first time, then 1, 2…
    func next() -> Int { lock.withLock { value in defer { value += 1 }; return value } }
}
