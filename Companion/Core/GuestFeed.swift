import DouyinFeed
import Foundation

/// One anonymous recommendation, as observed in the data Douyin's guest page loads.
public struct GuestVideo: Equatable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    public let mediaURL: URL
    /// Douyin's public identifier for the creator, when the page data carries one.
    public let authorID: String?

    public init(id: String, title: String, author: String, mediaURL: URL, authorID: String? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.mediaURL = mediaURL
        self.authorID = authorID
    }

    /// The entry the TV receives. `directURL` lets the TV stream from Douyin's video server itself;
    /// `playbackURL` is the relay through this Mac, which the TV uses when the direct address fails.
    public func publicEntry(base: String, code: String) -> [String: String] {
        var entry = ["id": id, "title": title, "author": author,
                     "playbackURL": "\(base)/api/media/\(id)?code=\(code)",
                     "sourceURL": "https://www.douyin.com/video/\(id)"]
        // The TV only accepts an encrypted direct address.
        if mediaURL.scheme?.lowercased() == "https" { entry["directURL"] = mediaURL.absoluteString }
        if let authorID { entry["authorID"] = authorID }
        return entry
    }
}

/// One video on a creator's public page: enough to show it in a grid. Its address is looked
/// up only when the viewer opens it.
public struct CreatorListing: Equatable, Sendable {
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

    public var publicEntry: [String: Any] {
        var entry: [String: Any] = ["id": id, "title": title]
        if let coverURL { entry["coverURL"] = coverURL.absoluteString }
        if let duration { entry["duration"] = duration }
        return entry
    }
}

public struct GuestUnavailable: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// The upstream request the companion makes on the TV's behalf.
public struct PlaybackRequest: Sendable {
    public let url: URL
    public var headers: [String: String]
    public init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }
}

/// The guest session: a real browser view in the app, a fake in tests.
public protocol GuestSource: Sendable {
    func fetch() async throws -> [GuestVideo]
    func playback(id: String) async throws -> PlaybackRequest
    /// The videos a creator's public page shows a guest.
    func creatorVideos(creatorID: String) async throws -> [CreatorListing]
    /// One video from a creator's page, with the address its public page plays.
    func video(id: String) async throws -> GuestVideo
    /// Comments or replies the video page shows to a guest.
    func comments(videoID: String, parentID: String?, cursor: Int) async throws -> CommentPage
}

public enum GuestFeedParser {
    /// Accepts both the feed JSON the page requests and the page's embedded JSON.
    public static func extract(jsonText: String) -> [GuestVideo] {
        guard let payload = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8), options: [.fragmentsAllowed]) else {
            return []
        }
        return extract(from: payload)
    }

    public static func extract(from payload: Any) -> [GuestVideo] {
        var pending: [Any] = [payload]
        var result: [GuestVideo] = []
        var seen = Set<String>()
        var visited = 0
        while let node = pending.popLast(), visited < 50_000 {
            visited += 1
            if let list = node as? [Any] {
                pending.append(contentsOf: list.reversed())
                continue
            }
            guard let object = node as? [String: Any] else { continue }
            guard object["aweme_id"] != nil, let video = object["video"] as? [String: Any] else {
                // JSON objects are unordered here; sorting keeps the walk repeatable.
                pending.append(contentsOf: object.keys.sorted().reversed().compactMap { object[$0] })
                continue
            }
            if truthy(object["is_ads"]) || truthy(object["is_ad"]) || truthy(object["ad_info"]) { continue }
            let identifier = text(object["aweme_id"])
            guard isVideoIdentifier(identifier), !seen.contains(identifier) else { continue }
            // Prefer the regular H.264 address; retain the site's own fallback order.
            var addresses: [Any?] = [video["play_addr_h264"], video["play_addr"]]
            for entry in video["bit_rate"] as? [Any] ?? [] {
                if let entry = entry as? [String: Any], !truthy(entry["is_h265"]) {
                    addresses.append(entry["play_addr"])
                }
            }
            let url = addresses.lazy
                .compactMap { $0 as? [String: Any] }
                .flatMap { $0["url_list"] as? [Any] ?? [] }
                .compactMap { mediaURL($0) }
                .first
            guard let url else { continue }
            let author = object["author"] as? [String: Any] ?? [:]
            let creator = text(author["sec_uid"])
            result.append(GuestVideo(
                id: identifier,
                title: truthy(object["desc"]) ? text(object["desc"]) : "Douyin video",
                author: truthy(author["nickname"]) ? text(author["nickname"]) : "Douyin creator",
                mediaURL: url,
                authorID: CreatorListParser.isCreatorIdentifier(creator) ? creator : nil))
            seen.insert(identifier)
        }
        return result
    }

    public static func mediaURL(_ value: Any?) -> URL? {
        guard var string = value as? String else { return nil }
        if string.hasPrefix("//") { string = "https:" + string }
        guard let parts = URLComponents(string: string), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return URL(string: string)
    }

    public static func isVideoIdentifier(_ value: String) -> Bool {
        (8...30).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }

    static func truthy(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: false
        case let string as String: !string.isEmpty
        case let number as NSNumber: number.boolValue
        case let list as [Any]: !list.isEmpty
        case let object as [String: Any]: !object.isEmpty
        default: true
        }
    }
}

public enum CreatorListParser {
    /// Reads the list a creator's public page requests: `{"aweme_list": [...]}`.
    public static func extract(jsonText: String) -> [CreatorListing] {
        guard let payload = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any],
              let list = payload["aweme_list"] as? [Any] else { return [] }
        var result: [CreatorListing] = []
        var seen = Set<String>()
        for case let object as [String: Any] in list {
            let identifier = GuestFeedParser.text(object["aweme_id"])
            guard GuestFeedParser.isVideoIdentifier(identifier), seen.insert(identifier).inserted,
                  !GuestFeedParser.truthy(object["images"]),  // Picture posts have nothing to play.
                  let video = object["video"] as? [String: Any] else { continue }
            let cover = ((video["cover"] as? [String: Any])?["url_list"] as? [Any] ?? []).lazy
                .compactMap { GuestFeedParser.mediaURL($0) }
                .first { $0.scheme?.lowercased() == "https" }
            let seconds = (video["duration"] as? NSNumber)?.intValue ?? 0
            result.append(CreatorListing(
                id: identifier,
                title: GuestFeedParser.truthy(object["desc"]) ? GuestFeedParser.text(object["desc"]) : "Douyin video",
                coverURL: cover,
                duration: seconds > 0 ? seconds : nil))
        }
        return result
    }

    /// Douyin's public creator identifiers are URL-safe text; anything else is not put in an address.
    public static func isCreatorIdentifier(_ value: String) -> Bool {
        (16...128).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }
}

public enum GuestFreshness {
    /// Douyin's video addresses stop working about 3 to 4 hours after the page received them.
    /// A video waiting longer than this is not handed to the TV, which needs time to play it.
    public static let limit: TimeInterval = 60 * 60

    public static func isFresh(seen: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(seen) < limit
    }
}

public enum GuestCookies {
    /// The Cookie header a browser would send for `url`, from the guest session's own cookies.
    public static func header(for url: URL, from cookies: [HTTPCookie], now: Date = Date()) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        let matching = cookies.filter { cookie in
            if let expires = cookie.expiresDate, expires <= now { return false }
            if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }
            let domain = cookie.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            guard host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare)) else { return false }
            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            return cookiePath == "/" || path == cookiePath
                || path.hasPrefix(cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/")
        }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
