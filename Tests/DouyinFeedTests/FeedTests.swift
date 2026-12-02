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

@Test func keepsAnEncryptedDirectAddressAndIgnoresAnyOther() throws {
    let base = URL(string: "http://Mac.local:8787")!
    func decoded(direct: String?) throws -> FeedVideo {
        var entry = ["id": "123", "title": "", "author": "", "playbackURL": "http://Mac.local:8787/api/media/123"]
        entry["directURL"] = direct
        let data = try JSONSerialization.data(withJSONObject: ["videos": [entry]])
        return try #require(try FeedPage.decode(data, bridgeURL: base).videos.first)
    }
    #expect(try decoded(direct: "https://video.example/clip.mp4?sig=1").directURL?.host == "video.example")
    #expect(try decoded(direct: nil).directURL == nil)
    for unsafe in ["http://video.example/clip.mp4", "file:///private/clip.mp4", "https://user:secret@video.example/clip.mp4",
                   "https:///clip.mp4"] {
        let video = try decoded(direct: unsafe)
        #expect(video.directURL == nil)
        // The relay through the Mac is still there to fall back on.
        #expect(video.playbackURL.host == "Mac.local")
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

@Test func keepsOnlyAPlainCreatorIdentifier() throws {
    let base = URL(string: "http://Mac.local:8787")!
    func decoded(authorID: String?) throws -> FeedVideo {
        var entry = ["id": "123", "title": "", "author": "", "playbackURL": "http://Mac.local:8787/api/media/123"]
        entry["authorID"] = authorID
        let data = try JSONSerialization.data(withJSONObject: ["videos": [entry]])
        return try #require(try FeedPage.decode(data, bridgeURL: base).videos.first)
    }
    #expect(try decoded(authorID: "MS4wLjABAAAA_example-creator_0123456789").authorID == "MS4wLjABAAAA_example-creator_0123456789")
    for unusable in [nil, "", "short", "has/a/slash/in/it/0123456789", "has a space in it 0123456789", "query?x=1&y=2_0123456789"] {
        #expect(try decoded(authorID: unusable).authorID == nil)
    }
}

@Test func creatorPageKeepsNumericVideosAndEncryptedCovers() throws {
    let data = Data("""
    {"videos": [
      {"id": "7000000000000000001", "title": "First", "coverURL": "https://img.example/a.png", "duration": 179},
      {"id": "7000000000000000002", "title": "Second", "coverURL": "http://img.example/b.png", "duration": 0},
      {"id": "7000000000000000003", "title": "Third"}
    ]}
    """.utf8)
    #expect(try CreatorPage.decode(data).videos == [
        CreatorVideo(id: "7000000000000000001", title: "First", coverURL: URL(string: "https://img.example/a.png"), duration: 179),
        CreatorVideo(id: "7000000000000000002", title: "Second"),
        CreatorVideo(id: "7000000000000000003", title: "Third"),
    ])
    for bad in [#"{"videos":[{"id":"../feed","title":""}]}"#,
                #"{"videos":[{"id":"7000000000000000001","title":""},{"id":"7000000000000000001","title":""}]}"#,
                #"{"nothing":true}"#] {
        #expect(throws: FeedError.invalidFeed) { try CreatorPage.decode(Data(bad.utf8)) }
    }
}

private let creatorA = "MS4wLjABAAAA_example-creator_0123456789"
private let creatorB = "MS4wLjABAAAA_another-creator_9876543210"

@Test func followingAddsRemovesAndSurvivesStorage() {
    var list = FollowList()
    #expect(list.toggle(id: creatorA, name: "  First  ") == true)
    #expect(list.toggle(id: creatorB, name: "") == true)
    #expect(list.creators == [FollowedCreator(id: creatorB, name: "Douyin creator"), FollowedCreator(id: creatorA, name: "First")])
    #expect(list.contains(creatorA))

    let restored = FollowList(stored: list.stored)
    #expect(restored == list)

    #expect(list.toggle(id: creatorA, name: "First") == false)
    #expect(list.creators.map(\.id) == [creatorB])
    #expect(!list.contains(creatorA))
}

@Test func followingIgnoresUnusableIdentifiersAndUnreadableStorage() {
    var list = FollowList()
    #expect(list.toggle(id: "../feed", name: "Nobody") == false)
    #expect(list.creators.isEmpty)
    #expect(FollowList(stored: "").creators.isEmpty)
    #expect(FollowList(stored: "not json").creators.isEmpty)
    // Stored entries are checked again when read back.
    let tampered = #"[{"id":"bad id","name":"x"},{"id":"\#(creatorA)","name":"Kept"},{"id":"\#(creatorA)","name":"Duplicate"}]"#
    #expect(FollowList(stored: tampered).creators == [FollowedCreator(id: creatorA, name: "Kept")])
}

@Test func followingAgainMovesACreatorToTheFrontAndTheListIsBounded() {
    var list = FollowList()
    list.follow(id: creatorA, name: "First")
    list.follow(id: creatorB, name: "Second")
    list.follow(id: creatorA, name: "First, renamed")
    #expect(list.creators == [FollowedCreator(id: creatorA, name: "First, renamed"), FollowedCreator(id: creatorB, name: "Second")])
    for number in 0..<(FollowList.limit + 20) {
        list.follow(id: "MS4wLjABAAAA_generated_creator_" + String(format: "%06d", number), name: "Creator \(number)")
    }
    #expect(list.creators.count == FollowList.limit)
    #expect(list.creators.first?.name == "Creator \(FollowList.limit + 19)")
}

@Test func upcomingVideosHeldTooLongAreDroppedButEarlierOnesStay() {
    let now = Date()
    let old = now.addingTimeInterval(-FeedFreshness.limit - 1)
    let videos = ["11111111", "22222222", "33333333", "44444444"].map {
        FeedVideo(id: $0, title: "t", author: "a", playbackURL: URL(string: "http://mac.local:8787/api/media/\($0)")!)
    }
    let received = ["11111111": old, "22222222": old, "33333333": old, "44444444": now]
    let kept = FeedFreshness.droppingStaleUpcoming(videos, after: 1, received: received, now: now)
    // The first two are the current and previous videos; of those still waiting, only the new one stays.
    #expect(kept.map(\.id) == ["11111111", "22222222", "44444444"])
    #expect(FeedFreshness.droppingStaleUpcoming(videos, after: 0, received: [:], now: now).count == 4)
}
