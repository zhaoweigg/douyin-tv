import Foundation

public struct FeedVideo: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    public let playbackURL: URL
    public let sourceURL: URL?

    public init(id: String, title: String, author: String, playbackURL: URL, sourceURL: URL? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.playbackURL = playbackURL
        self.sourceURL = sourceURL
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
        return page
    }
}

public enum FeedError: LocalizedError, Equatable {
    case invalidAddress, invalidFeed, unpaired, unavailable(String)
    public var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter a bridge address such as http://MacBook.local:8787."
        case .invalidFeed: "The bridge returned an invalid video feed. Update the bridge and try again."
        case .unpaired: "The pairing code did not match. Check the code in the bridge terminal."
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
        var request = URLRequest(url: configuration.url.appendingPathComponent("api/feed"))
        request.setValue(configuration.code, forHTTPHeaderField: "X-Pairing-Code")
        request.timeoutInterval = 55
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw FeedError.invalidFeed }
        if response.statusCode == 401 { throw FeedError.unpaired }
        guard response.statusCode == 200 else {
            let message = (try? JSONDecoder().decode(BridgeMessage.self, from: data).message)
                ?? "The bridge could not load videos. Check its terminal and try again."
            throw FeedError.unavailable(message)
        }
        return try FeedPage.decode(data, bridgeURL: configuration.url)
    }
}

private struct BridgeMessage: Decodable { let message: String }
