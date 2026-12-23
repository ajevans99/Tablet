import Foundation
import MCP
import Network
import Synchronization

/// An HTTP/1.1 server on the loopback interface, for the MCP endpoint.
///
/// The MCP SDK's transports are framework-neutral: they take an ``MCP/HTTPRequest`` and return
/// an ``MCP/HTTPResponse``. This is the socket side: it listens on `127.0.0.1` only, reads
/// requests (keep-alive and pipelining included), and writes each response, streaming a
/// server-sent-event body with chunked encoding.
public final class LocalHTTPServer: Sendable {
    public typealias Handler = @Sendable (MCP.HTTPRequest) async -> MCP.HTTPResponse

    /// Connections served at once; more wait in the listen backlog.
    static let maxConnections = 32

    public let port: UInt16
    private let listener: NWListener
    private let state: Mutex<State>
    private let queue: DispatchQueue
    private let closed: ListenerClosed

    private struct State {
        var connections: [ObjectIdentifier: NWConnection] = [:]
        var isStopped = false
    }

    private init(port: UInt16, listener: NWListener, queue: DispatchQueue, closed: ListenerClosed) {
        self.port = port
        self.listener = listener
        self.queue = queue
        self.closed = closed
        self.state = Mutex(State())
    }

    /// Listens on `127.0.0.1:port` and serves each request with `handler`. Pass port 0 for any
    /// free port. Returns once listening; throws if the port can't be used (for example, it's
    /// taken).
    public static func start(port: UInt16, handler: @escaping Handler) async throws -> LocalHTTPServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "TabletMCP.LocalHTTPServer")

        let ready = Mutex<CheckedContinuation<UInt16, any Error>?>(nil)
        let closed = ListenerClosed()
        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            ready.withLock { $0 = continuation }
            listener.stateUpdateHandler = { state in
                let resume: (Result<UInt16, any Error>) -> Void = { result in
                    ready.withLock { pending in
                        pending?.resume(with: result)
                        pending = nil
                    }
                }
                switch state {
                case .ready:
                    resume(.success(listener.port?.rawValue ?? port))
                case .failed(let error), .waiting(let error):
                    resume(.failure(error))
                    listener.cancel()
                case .cancelled:
                    closed.signal()
                    resume(.failure(CancellationError()))
                default:
                    break
                }
            }
            // Refuse connections until the server object exists to track them.
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }

        let server = LocalHTTPServer(port: bound, listener: listener, queue: queue, closed: closed)
        listener.newConnectionHandler = { [weak server] connection in
            guard let server else { return connection.cancel() }
            server.accept(connection, handler: handler)
        }
        return server
    }

    /// Stops listening and closes every connection, ending requests in flight. Returns once the
    /// listening socket is closed, so the port can be listened on again.
    public func stop() async {
        cancel()
        await closed.wait()
    }

    private func cancel() {
        let connections = state.withLock { state in
            state.isStopped = true
            defer { state.connections = [:] }
            return Array(state.connections.values)
        }
        listener.cancel()
        for connection in connections { connection.cancel() }
    }

    deinit {
        cancel()
    }

    private func accept(_ connection: NWConnection, handler: @escaping Handler) {
        let id = ObjectIdentifier(connection)
        let accepted = state.withLock { state in
            guard !state.isStopped, state.connections.count < Self.maxConnections else { return false }
            state.connections[id] = connection
            return true
        }
        guard accepted else { return connection.cancel() }
        let task = Task {
            await HTTPConnection(connection: connection).serve(handler: handler)
            connection.cancel()
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                // The client went away: stop its request, which ends an SSE stream.
                task.cancel()
                self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }
}

/// Tells those waiting when a listener is cancelled. Cancelling closes its socket
/// asynchronously, so the port is only free once the listener reports `.cancelled`.
private final class ListenerClosed: Sendable {
    private let state = Mutex<(isClosed: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func signal() {
        let waiters = state.withLock { state in
            state.isClosed = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let isClosed = state.withLock { state in
                if !state.isClosed { state.waiters.append(continuation) }
                return state.isClosed
            }
            if isClosed { continuation.resume() }
        }
    }
}

/// One client connection: reads requests and writes responses until either side closes.
private struct HTTPConnection {
    let connection: NWConnection

    func serve(handler: LocalHTTPServer.Handler) async {
        var parser = HTTPRequestParser()
        do {
            while !Task.isCancelled {
                let event: HTTPRequestParser.Event?
                do {
                    event = try parser.next()
                } catch {
                    let response = MCP.HTTPResponse.error(statusCode: error.status, .invalidRequest(error.message))
                    try await write(response, keepAlive: false)
                    return
                }
                switch event {
                case .sendContinue:
                    try await send(HTTPResponseHead.encode(status: 100, fields: []))
                case .request(let message):
                    let request = MCP.HTTPRequest(
                        method: message.method,
                        headerFields: message.fields.map { (name: $0.name, value: $0.value) },
                        body: message.body.isEmpty ? nil : message.body,
                        path: message.path
                    )
                    let response = await handler(request)
                    let keepAlive = try await write(response, keepAlive: message.keepsAlive)
                    guard keepAlive else { return }
                case nil:
                    guard let data = try await receive() else { return }
                    parser.append(data)
                }
            }
        } catch {
            // The connection failed or closed; nothing to answer.
        }
    }

    /// Writes `response`. Returns whether the connection can take another request.
    @discardableResult
    private func write(_ response: MCP.HTTPResponse, keepAlive: Bool) async throws -> Bool {
        var fields = response.headers
            .filter { !HTTPResponseHead.framingFields.contains($0.key.lowercased()) }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
        switch response.body {
        case .empty:
            fields.append(("Content-Length", "0"))
            fields.append(("Connection", keepAlive ? "keep-alive" : "close"))
            try await send(HTTPResponseHead.encode(status: response.statusCode, fields: fields))
            return keepAlive
        case .data(let data):
            fields.append(("Content-Length", String(data.count)))
            fields.append(("Connection", keepAlive ? "keep-alive" : "close"))
            var bytes = HTTPResponseHead.encode(status: response.statusCode, fields: fields)
            bytes.append(data)
            try await send(bytes)
            return keepAlive
        case .stream(let events):
            fields.append(("Transfer-Encoding", "chunked"))
            fields.append(("Connection", keepAlive ? "keep-alive" : "close"))
            try await send(HTTPResponseHead.encode(status: response.statusCode, fields: fields))
            var completed = true
            do {
                for try await event in events where !event.isEmpty {
                    try await send(HTTPResponseHead.chunk(event))
                }
            } catch {
                // The stream ended early; end the response, then close the connection so the
                // client doesn't mistake it for a complete one.
                completed = false
            }
            try await send(HTTPResponseHead.lastChunk)
            return keepAlive && completed && !Task.isCancelled
        }
    }

    /// The next bytes from the client, or `nil` once it has closed its side.
    private func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            )
        }
    }
}
