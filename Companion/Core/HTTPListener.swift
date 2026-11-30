import Foundation
import Network

/// The request line and headers of one HTTP/1.1 request. Bodies are not read; the bridge only serves GET and HEAD.
public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    public let target: String
    public let headers: [String: String]

    public var path: String {
        String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    public func query(_ name: String) -> String? {
        URLComponents(string: "http://localhost" + target)?.queryItems?.first { $0.name == name }?.value
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public static func parse(_ head: Data) -> HTTPRequest? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), parts[1].hasPrefix("/") else { return nil }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: String(parts[0]), target: String(parts[1]), headers: headers)
    }
}

/// Writes one response to one connection. Every response closes the connection.
public final class HTTPExchange: @unchecked Sendable {
    private let connection: NWConnection
    public let remoteHost: String

    init(connection: NWConnection) {
        self.connection = connection
        if case .hostPort(let host, _) = connection.endpoint { remoteHost = "\(host)" } else { remoteHost = "client" }
    }

    public func sendHead(status: Int, headers: [(String, String)]) async throws {
        var text = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers + [("Connection", "close")] { text += "\(name): \(value)\r\n" }
        try await send(Data((text + "\r\n").utf8))
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    public func respond(status: Int, json: Data, headOnly: Bool = false) async {
        do {
            try await sendHead(status: status, headers: [
                ("Content-Type", "application/json; charset=utf-8"),
                ("Content-Length", "\(json.count)"), ("Cache-Control", "no-store")])
            if !headOnly { try await send(json) }
        } catch {}  // The client went away; there is nobody left to tell.
    }

    public func respond(status: Int, message: String, headOnly: Bool = false) async {
        await respond(status: status, json: Self.json(["message": message]), headOnly: headOnly)
    }

    public static func json(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
    }

    func finish() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in continuation.resume() })
        }
        connection.cancel()
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 410: "Gone"
        case 416: "Range Not Satisfiable"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

/// A small HTTP/1.1 listener on Network.framework, enough for the TV app and AVPlayer.
public final class HTTPListener: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest, HTTPExchange) async -> Void

    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.douyintv.companion.http")
    private var waiting: CheckedContinuation<UInt16, Error>?  // Touched only on `queue`.

    /// `port` 0 picks a free port. `loopbackOnly` keeps the listener off the network.
    public init(port: UInt16, loopbackOnly: Bool, handler: @escaping Handler) throws {
        let parameters = NWParameters.tcp
        let localPort = NWEndpoint.Port(rawValue: port) ?? .any
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: localPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: localPort)
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Task { await Self.serve(connection, handler: handler) }
        }
    }

    /// Starts listening and returns the bound port.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                waiting = continuation
                listener.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready:
                        waiting?.resume(returning: listener.port?.rawValue ?? 0)
                        waiting = nil
                    case .failed(let error), .waiting(let error):
                        // A port that is already taken reports `.waiting`; treat it as a failure, not a pause.
                        waiting?.resume(throwing: error)
                        waiting = nil
                        listener.cancel()
                    case .cancelled:
                        waiting?.resume(throwing: CancellationError())
                        waiting = nil
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
        }
    }

    public func stop() { listener.cancel() }

    private static func serve(_ connection: NWConnection, handler: Handler) async {
        // A client that connects and never sends a request does not hold a task forever.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(15)); connection.cancel() } catch {}
        }
        let head = await readHead(connection)
        watchdog.cancel()
        let exchange = HTTPExchange(connection: connection)
        if let head {
            if let request = HTTPRequest.parse(head) {
                await handler(request, exchange)
            } else {
                await exchange.respond(status: 400, message: "Bad request.")
            }
        }
        await exchange.finish()
    }

    private static func readHead(_ connection: NWConnection) async -> Data? {
        let terminator = Data("\r\n\r\n".utf8)
        var buffer = Data()
        while buffer.count < 32 * 1024 {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, _, _ in
                    continuation.resume(returning: data)
                }
            }
            guard let chunk, !chunk.isEmpty else { return nil }
            buffer.append(chunk)
            if let end = buffer.range(of: terminator) { return buffer.subdata(in: 0..<end.lowerBound) }
        }
        return nil
    }
}
