import Foundation

public struct FeedVideo: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    /// The relay through the Mac. Always present; used when there is no direct address or it fails.
    public let playbackURL: URL
    /// Douyin's own video address, when the Mac supplies one. The TV streams from it without the Mac.
    public let directURL: URL?
    public let sourceURL: URL?
    /// Douyin's public identifier for the creator, when the Mac supplies one. It opens their page.
    public let authorID: String?

    public init(id: String, title: String, author: String, playbackURL: URL, directURL: URL? = nil,
                sourceURL: URL? = nil, authorID: String? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.playbackURL = playbackURL
        self.directURL = directURL
        self.sourceURL = sourceURL
        self.authorID = authorID
    }

    /// A direct address is used only if it is plain HTTPS, and a creator identifier only if it is
    /// plain URL-safe text; anything else is dropped rather than trusted.
    func keepingOnlySafeExtras() -> FeedVideo {
        FeedVideo(id: id, title: title, author: author, playbackURL: playbackURL,
                  directURL: directURL.flatMap { $0.isPlainHTTPS ? $0 : nil }, sourceURL: sourceURL,
                  authorID: authorID.flatMap { Self.isCreatorID($0) ? $0 : nil })
    }

    static func isCreatorID(_ value: String) -> Bool {
        (16...128).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }
}

extension URL {
    var isPlainHTTPS: Bool {
        scheme?.lowercased() == "https" && !(host ?? "").isEmpty && user == nil && password == nil
    }
}

/// One video on a creator's page. It carries no address; the Mac looks that up when it is opened.
public struct CreatorVideo: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let coverURL: URL?
    public let duration: Int?

    public init(id: String, title: String, coverURL: URL? = nil, duration: Int? = nil) {
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.duration = duration
    }
}

public struct CreatorPage: Codable, Equatable, Sendable {
    public let videos: [CreatorVideo]
    public init(videos: [CreatorVideo]) { self.videos = videos }

    public static func decode(_ data: Data) throws -> CreatorPage {
        guard let page = try? JSONDecoder().decode(CreatorPage.self, from: data) else { throw FeedError.invalidFeed }
        var ids = Set<String>()
        var videos: [CreatorVideo] = []
        for video in page.videos {
            // The identifier becomes part of a request to the Mac, so it must be a plain number.
            guard (8...30).contains(video.id.utf8.count), video.id.utf8.allSatisfy({ (48...57).contains($0) }),
                  ids.insert(video.id).inserted else { throw FeedError.invalidFeed }
            videos.append(CreatorVideo(id: video.id, title: video.title,
                                       coverURL: video.coverURL.flatMap { $0.isPlainHTTPS ? $0 : nil },
                                       duration: video.duration.flatMap { $0 > 0 ? $0 : nil }))
        }
        return CreatorPage(videos: videos)
    }
}

public struct FeedPage: Codable, Equatable, Sendable {
    public let videos: [FeedVideo]
    public init(videos: [FeedVideo]) { self.videos = videos }

    public static func decode(_ data: Data, bridgeURL: URL) throws -> FeedPage {
        let page = try JSONDecoder().decode(FeedPage.self, from: data)
        var ids = Set<String>()
        for video in page.videos {
            guard !video.id.isEmpty, ids.insert(video.id).inserted,
                  video.playbackURL.scheme == bridgeURL.scheme,
                  video.playbackURL.host?.lowercased() == bridgeURL.host?.lowercased(),
                  video.playbackURL.port == bridgeURL.port,
                  video.playbackURL.user == nil, video.playbackURL.password == nil else {
                throw FeedError.invalidFeed
            }
        }
        return FeedPage(videos: page.videos.map { $0.keepingOnlySafeExtras() })
    }
}

public enum FeedError: LocalizedError, Equatable {
    case invalidAddress, invalidFeed, unpaired, unavailable(String)
    public var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter the address shown in Douyin TV Companion, such as http://MacBook.local:8787."
        case .invalidFeed: "Your Mac returned an invalid video feed. Update Douyin TV Companion and try again."
        case .unpaired: "The pairing code did not match. Check the code under the Douyin TV Companion icon in your Mac's menu bar."
        case .unavailable(let message): message
        }
    }
}

public struct BridgeConfiguration: Sendable {
    public let url: URL
    public let code: String

    public init(address: String, code: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let host = url.host, !host.isEmpty,
              ["https", "http"].contains(url.scheme), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path) else {
            throw FeedError.invalidAddress
        }
        // Unencrypted transport is limited to local hostnames. Use HTTPS for remote bridges.
        guard url.scheme == "https" || host.lowercased().hasSuffix(".local") || host.lowercased() == "localhost" else {
            throw FeedError.invalidAddress
        }
        self.url = url
        self.code = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

public struct BridgeClient: Sendable {
    public let configuration: BridgeConfiguration
    public init(configuration: BridgeConfiguration) { self.configuration = configuration }

    public func fetch() async throws -> FeedPage {
        try FeedPage.decode(try await get("api/feed"), bridgeURL: configuration.url)
    }

    /// The videos a creator's public page shows a guest.
    public func creator(id: String) async throws -> CreatorPage {
        guard FeedVideo.isCreatorID(id) else { throw FeedError.invalidFeed }
        return try CreatorPage.decode(try await get("api/creator/\(id)"))
    }

    /// One of a creator's videos, with addresses to play it from.
    public func video(id: String) async throws -> FeedVideo {
        let data = try await get("api/video/\(id)")
        guard let entry = try? JSONDecoder().decode(SingleVideo.self, from: data).video, entry.id == id,
              let page = try? JSONEncoder().encode(FeedPage(videos: [entry])),
              let video = try FeedPage.decode(page, bridgeURL: configuration.url).videos.first else {
            throw FeedError.invalidFeed
        }
        return video
    }

    public func comments(videoID: String, parentID: String? = nil, cursor: Int = 0) async throws -> CommentPage {
        guard VideoComment.isIdentifier(videoID), parentID.map(VideoComment.isIdentifier) ?? true, cursor >= 0 else {
            throw FeedError.unavailable("This comment thread could not be opened.")
        }
        let path = parentID.map { "api/comments/\(videoID)/\($0)/replies" } ?? "api/comments/\(videoID)"
        let data = try await get(path, query: [URLQueryItem(name: "cursor", value: String(cursor))])
        guard let page = try? JSONDecoder().decode(CommentPage.self, from: data),
              page.comments.allSatisfy({ VideoComment.isIdentifier($0.id) && $0.replyCount >= 0 }),
              page.nextCursor.map({ $0 > cursor }) ?? true else {
            throw FeedError.unavailable("Your Mac returned an invalid comments page.")
        }
        return page
    }

    private func get(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        let url = configuration.url.appendingPathComponent(path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
        request.setValue(configuration.code, forHTTPHeaderField: "X-Pairing-Code")
        request.timeoutInterval = 55
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw FeedError.invalidFeed }
        if response.statusCode == 401 { throw FeedError.unpaired }
        if response.statusCode == 404 {
            throw FeedError.unavailable("This needs a newer Douyin TV Companion on your Mac.")
        }
        guard response.statusCode == 200 else {
            let message = (try? JSONDecoder().decode(BridgeMessage.self, from: data).message)
                ?? "Your Mac could not load videos. Check Douyin TV Companion in your Mac's menu bar and try again."
            throw FeedError.unavailable(message)
        }
        return data
    }
}

private struct SingleVideo: Decodable { let video: FeedVideo }
private struct BridgeMessage: Decodable { let message: String }

public enum FeedFreshness {
    /// Douyin's video addresses expire a few hours after the Mac received them, so a video the
    /// TV has held longer than this is asked for again instead of played.
    public static let limit: TimeInterval = 90 * 60

    public static func isFresh(received: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(received) < limit
    }

    /// `videos` without the entries after `index` that were received too long ago.
    public static func droppingStaleUpcoming(
        _ videos: [FeedVideo], after index: Int, received: [String: Date], now: Date = Date()
    ) -> [FeedVideo] {
        videos.enumerated().filter { position, video in
            position <= index || isFresh(received: received[video.id] ?? now, now: now)
        }.map(\.element)
    }
}
