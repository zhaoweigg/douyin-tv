import Foundation
import Testing
@testable import DouyinFeed

@Test func trimsPairingInputAndAcceptsLocalBridge() throws {
    let config = try BridgeConfiguration(address: " http://MacBook.local:8787 \n", code: " ab123456 ")
    #expect(config.url.host == "MacBook.local")
    #expect(config.code == "AB123456")
}

@Test func rejectsUnsafeOrMalformedBridgeAddresses() {
    for address in ["file:///tmp/feed", "http://remote.example", "http://192.168.1.4:8787",
                    "http://user:password@Mac.local", "https://example.com/feed",
                    "https://example.com?key=secret", "not an address"] {
        #expect(throws: FeedError.invalidAddress) {
            try BridgeConfiguration(address: address, code: "ABCD")
        }
    }
}

@Test func acceptsHTTPSBridge() throws {
    let config = try BridgeConfiguration(address: "https://bridge.example", code: "a")
    #expect(config.url.scheme == "https")
}

@Test func validatesPlaybackOriginAndUniqueIdentifiers() throws {
    let base = URL(string: "http://Mac.local:8787")!
    let valid = FeedVideo(id: "123", title: "视频", author: "作者",
                          playbackURL: base.appendingPathComponent("api/media/123"))
    let encoded = try JSONEncoder().encode(FeedPage(videos: [valid]))
    #expect(try FeedPage.decode(encoded, bridgeURL: base).videos == [valid])
    let duplicate = try JSONEncoder().encode(FeedPage(videos: [valid, valid]))
    #expect(throws: FeedError.invalidFeed) { try FeedPage.decode(duplicate, bridgeURL: base) }
    for url in ["http://another.local:8787/video", "http://Mac.local:9000/video",
                "https://Mac.local:8787/video", "file:///private/video.mp4",
                "http://user:secret@Mac.local:8787/video"] {
        let entry = FeedVideo(id: "456", title: "", author: "", playbackURL: URL(string: url)!)
        let data = try JSONEncoder().encode(FeedPage(videos: [entry]))
        #expect(throws: FeedError.invalidFeed) { try FeedPage.decode(data, bridgeURL: base) }
    }
}

@Test func emptyFeedDecodesWithoutInventingVideos() throws {
    let data = Data(#"{"videos":[]}"#.utf8)
    #expect(try FeedPage.decode(data, bridgeURL: URL(string: "http://Mac.local")!).videos.isEmpty)
}

@Test func bridgeHostComparisonIgnoresCase() throws {
    let video = FeedVideo(id: "123", title: "Video", author: "Creator",
                          playbackURL: URL(string: "http://MAC.local:8787/api/media/123")!)
    let data = try JSONEncoder().encode(FeedPage(videos: [video]))
    #expect(try FeedPage.decode(data, bridgeURL: URL(string: "http://mac.local:8787")!).videos.count == 1)
}
