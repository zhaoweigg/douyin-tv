import DouyinFeed
import Foundation
import os

/// The HTTP contract the TV app speaks: `/health`, `/api/feed`, `/api/media/<id>`,
/// `/api/creator/<creator id>`, `/api/video/<id>`, and `/api/comments/<id>`.
public final class BridgeServer: Sendable {
    public let publicURL: String
    private let guest: any GuestSource
    private let session: URLSession
    private let pairing: OSAllocatedUnfairLock<String>
    private let gate = FeedGate()
    private let log: @Sendable (String) -> Void

    public init(publicURL: String, code: String, guest: any GuestSource,
                session: URLSession = BridgeServer.makeSession(),
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        var base = publicURL
        while base.hasSuffix("/") { base.removeLast() }
        self.publicURL = base
        self.guest = guest
        self.session = session
        self.pairing = OSAllocatedUnfairLock(initialState: code.uppercased())
        self.log = log
    }

    /// The pairing code only connects a TV to this Mac. It is not a Douyin credential.
    public var code: String {
        get { pairing.withLock { $0 } }
        set { pairing.withLock { $0 = newValue.uppercased() } }
    }

    /// Upstream requests carry exactly the headers the guest session supplies; nothing is stored.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 25
        return URLSession(configuration: configuration)
    }

    public func handle(_ request: HTTPRequest, _ exchange: HTTPExchange) async {
        let head = request.method == "HEAD"
        // Never log query strings, pairing codes, upstream addresses, or cookies.
        log("\(exchange.remoteHost) \(request.method) \(request.path)")
        guard head || request.method == "GET" else {
            await exchange.respond(status: 405, message: "Only GET and HEAD are supported.")
            return
        }
        let path = request.path
        if path == "/health" {
            await exchange.respond(status: 200, json: HTTPExchange.json(["status": "ok", "mode": "anonymous"]), headOnly: head)
            return
        }
        guard authorized(request) else {
            await exchange.respond(status: 401, message: "Pairing code required.", headOnly: head)
            return
        }
        if path == "/api/feed" {
            await feed(exchange, head: head)
        } else if path.hasPrefix("/api/media/"),
                  GuestFeedParser.isVideoIdentifier(String(path.dropFirst("/api/media/".count))) {
            await media(String(path.dropFirst("/api/media/".count)), request, exchange, head: head)
        } else if path.hasPrefix("/api/creator/"),
                  CreatorListParser.isCreatorIdentifier(String(path.dropFirst("/api/creator/".count))) {
            await answer(exchange, head: head) {
                let videos = try await self.guest.creatorVideos(creatorID: String(path.dropFirst("/api/creator/".count)))
                return ["videos": videos.map(\.publicEntry)]
            }
        } else if path.hasPrefix("/api/video/"),
                  GuestFeedParser.isVideoIdentifier(String(path.dropFirst("/api/video/".count))) {
            await answer(exchange, head: head) {
                let video = try await self.guest.video(id: String(path.dropFirst("/api/video/".count)))
                return ["video": video.publicEntry(base: self.publicURL, code: self.code)]
            }
        } else if path.hasPrefix("/api/comments/") {
            await comments(request, exchange, head: head)
        } else {
            await exchange.respond(status: 404, message: "Not found.", headOnly: head)
        }
    }

    private func comments(_ request: HTTPRequest, _ exchange: HTTPExchange, head: Bool) async {
        let parts = request.path.dropFirst("/api/comments/".count).components(separatedBy: "/")
        let cursor = Int(request.query("cursor") ?? "0")
        guard let videoID = parts.first, VideoComment.isIdentifier(videoID), let cursor, cursor >= 0,
              parts.count == 1 || (parts.count == 3 && VideoComment.isIdentifier(parts[1]) && parts[2] == "replies") else {
            await exchange.respond(status: 400, message: "Invalid comment request.", headOnly: head)
            return
        }
        if head {
            await exchange.respond(status: 405, message: "Use GET to load comments.", headOnly: true)
            return
        }
        do {
            let page = try await guest.comments(videoID: videoID, parentID: parts.count == 3 ? parts[1] : nil, cursor: cursor)
            await exchange.respond(status: 200, json: try JSONEncoder().encode(page))
        } catch let error as GuestUnavailable {
            await exchange.respond(status: 503, message: error.message)
        } catch {
            await exchange.respond(status: 503, message: "The guest browser could not load comments. Try again.")
        }
    }

    /// Runs one guest lookup and answers with its JSON, or with the reason it is unavailable.
    private func answer(_ exchange: HTTPExchange, head: Bool,
                        _ lookup: @Sendable () async throws -> [String: Any]) async {
        if head {
            await exchange.respond(status: 405, message: "Use GET for this request.", headOnly: true)
            return
        }
        do {
            await exchange.respond(status: 200, json: HTTPExchange.json(try await lookup()))
        } catch let error as GuestUnavailable {
            await exchange.respond(status: 503, message: error.message)
        } catch {
            await exchange.respond(status: 503, message: "The guest browser stopped responding. Reopen the companion app.")
        }
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        let offered = Array((request.header("X-Pairing-Code") ?? request.query("code") ?? "").uppercased().utf8)
        let expected = Array(code.utf8)
        // Compare every byte so the time taken does not reveal how much matched.
        var difference = UInt8(offered.count == expected.count ? 0 : 1)
        for index in expected.indices { difference |= expected[index] ^ (index < offered.count ? offered[index] : 0) }
        return difference == 0 && !expected.isEmpty
    }

    private func feed(_ exchange: HTTPExchange, head: Bool) async {
        if head {
            await exchange.respond(status: 405, message: "Use GET to load recommendations.", headOnly: true)
            return
        }
        guard await gate.enter() else {
            await exchange.respond(status: 409, message: "Guest recommendations are already loading. Try again shortly.")
            return
        }
        let outcome: Result<[GuestVideo], Error>
        do { outcome = .success(try await guest.fetch()) } catch { outcome = .failure(error) }
        await gate.leave()
        switch outcome {
        case .success(let videos):
            let entries = videos.map { $0.publicEntry(base: publicURL, code: code) }
            await exchange.respond(status: 200, json: HTTPExchange.json(["videos": entries]))
        case .failure(let error as GuestUnavailable):
            await exchange.respond(status: 503, message: error.message)
        case .failure:
            await exchange.respond(status: 503, message: "The guest browser stopped responding. Reopen the companion app.")
        }
    }

    private func media(_ identifier: String, _ request: HTTPRequest, _ exchange: HTTPExchange, head: Bool) async {
        let range = request.header("Range")
        if let range, range.wholeMatch(of: /bytes=(?:\d+-\d*|-\d+)/) == nil {
            await exchange.respond(status: 416, message: "Only a single byte range is supported.", headOnly: head)
            return
        }
        let playback: PlaybackRequest
        do {
            playback = try await guest.playback(id: identifier)
        } catch {
            await exchange.respond(status: 410, message: "This video is no longer available. Try the next video.", headOnly: head)
            return
        }
        var upstream = URLRequest(url: playback.url)
        for (name, value) in playback.headers { upstream.setValue(value, forHTTPHeaderField: name) }
        // Ask for the bytes as stored so Content-Length and Content-Range pass through unchanged.
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range { upstream.setValue(range, forHTTPHeaderField: "Range") }

        let bytes: URLSession.AsyncBytes
        let response: HTTPURLResponse
        do {
            let (stream, raw) = try await session.bytes(for: upstream)
            guard let http = raw as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            (bytes, response) = (stream, http)
        } catch {
            await exchange.respond(status: 502, message: "Could not connect to the video server.", headOnly: head)
            return
        }
        defer { bytes.task.cancel() }
        guard (200..<300).contains(response.statusCode) else {
            await exchange.respond(status: response.statusCode == 416 ? 416 : 502,
                                   message: "Douyin did not serve this video. Try the next video.", headOnly: head)
            return
        }
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        guard contentType.hasPrefix("video/") || contentType.contains("octet-stream") else {
            await exchange.respond(status: 502, message: "Douyin returned an unsupported video format.", headOnly: head)
            return
        }
        var headers = [("Content-Type", contentType)]
        for name in ["Content-Length", "Content-Range", "Accept-Ranges"] {
            if let value = response.value(forHTTPHeaderField: name) { headers.append((name, value)) }
        }
        headers.append(("Cache-Control", "no-store"))
        do {
            try await exchange.sendHead(status: response.statusCode, headers: headers)
            if head { return }
            // Bytes are forwarded as they arrive; a video is never written to disk.
            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 64 * 1024 {
                    try await exchange.send(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { try await exchange.send(buffer) }
        } catch {}  // AVPlayer cancels requests on skips and while seeking.
    }
}

/// One feed request at a time, like the page it reads from.
private actor FeedGate {
    private var busy = false
    func enter() -> Bool {
        if busy { return false }
        busy = true
        return true
    }
    func leave() { busy = false }
}
