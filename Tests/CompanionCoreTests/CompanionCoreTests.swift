import DouyinFeed
import Foundation
import Testing
@testable import CompanionCore

private func item(_ identifier: Any = "1234567890123456789", _ extra: [String: Any] = [:]) -> [String: Any] {
    var value: [String: Any] = [
        "aweme_id": identifier, "desc": "视频标题", "author": ["nickname": "作者"],
        "video": ["play_addr": ["url_list": ["https://video.example/clip.mp4"]]],
    ]
    value.merge(extra) { _, new in new }
    return value
}

// MARK: Parser

@Test func parsesNestedFeedAndDeduplicates() {
    let videos = GuestFeedParser.extract(from: ["data": ["aweme_list": [item(), item()]]])
    #expect(videos.count == 1)
    #expect(videos.first?.author == "作者")
    #expect(videos.first?.title == "视频标题")
}

@Test func keepsFeedOrder() {
    let list = ["1111111111", "2222222222", "3333333333"].map { item($0) }
    #expect(GuestFeedParser.extract(from: ["aweme_list": list]).map(\.id) == ["1111111111", "2222222222", "3333333333"])
}

@Test func ignoresAdsPhotosAndMalformedEntries() {
    let payload: [Any] = [
        item("1234567890123456789", ["is_ads": true]), item("1234567890123456789", ["ad_info": ["advertiser": "x"]]),
        ["aweme_id": "123"], item("not-a-video"), item("1234567890123456789", ["video": [String: Any]()]),
        item("1234567890123456789", ["video": ["play_addr": ["url_list": ["javascript:alert(1)"]]]]),
    ]
    #expect(GuestFeedParser.extract(from: payload).isEmpty)
}

@Test func prefersRegularH264AndRetainsUpstreamQuery() {
    let video = item("1234567890123456789", ["video": [
        "play_addr_h264": ["url_list": ["//cdn.example/clip.mp4?signature=abc"]],
        "play_addr": ["url_list": ["https://cdn.example/hevc.mp4"]],
    ]])
    #expect(GuestFeedParser.extract(from: video).first?.mediaURL.absoluteString == "https://cdn.example/clip.mp4?signature=abc")
}

@Test func fallsBackToNonHEVCBitRates() {
    let video = item("1234567890123456789", ["video": ["bit_rate": [
        ["is_h265": 1, "play_addr": ["url_list": ["https://cdn.example/hevc.mp4"]]],
        ["is_h265": 0, "play_addr": ["url_list": ["https://cdn.example/avc.mp4"]]],
    ]]])
    #expect(GuestFeedParser.extract(from: video).first?.mediaURL.absoluteString == "https://cdn.example/avc.mp4")
}

@Test func unknownMetadataDoesNotCrashParser() {
    #expect(GuestFeedParser.extract(from: ["nothing": [NSNull(), 4, "text"]]).isEmpty)
    #expect(GuestFeedParser.extract(from: item("1234567890123456789", ["author": "invalid"])).first?.author == "Douyin creator")
    #expect(GuestFeedParser.extract(from: item("1234567890123456789", ["video": ["bit_rate": NSNull()]])).isEmpty)
    #expect(GuestFeedParser.extract(jsonText: "not json").isEmpty)
}

@Test func readsNumericIdentifiersFromJSONText() {
    let text = #"{"aweme_list":[{"aweme_id":7412345678901234567,"video":{"play_addr":{"url_list":["https://v.example/a.mp4"]}}}]}"#
    let videos = GuestFeedParser.extract(jsonText: text)
    #expect(videos.map(\.id) == ["7412345678901234567"])
    #expect(videos.first?.title == "Douyin video")
}

@Test func rejectsMediaAddressesWithCredentialsOrOtherSchemes() {
    for value in ["https://user:secret@cdn.example/a.mp4", "ftp://cdn.example/a.mp4", "file:///a.mp4", "/relative.mp4", ""] {
        #expect(GuestFeedParser.mediaURL(value) == nil)
    }
    #expect(GuestFeedParser.mediaURL(42) == nil)
}

// MARK: Cookies

@Test func sendsOnlyCookiesThatBelongToTheMediaHost() throws {
    func cookie(_ name: String, domain: String, path: String = "/", secure: Bool = false, expires: Date? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "v", .domain: domain, .path: path]
        if secure { properties[.secure] = "TRUE" }
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)!
    }
    let now = Date()
    let cookies = [
        cookie("site", domain: ".douyin.com"), cookie("exact", domain: "v3.douyin.com"),
        cookie("other", domain: ".example.com"), cookie("lookalike", domain: ".notdouyin.com"),
        cookie("scoped", domain: ".douyin.com", path: "/account"),
        cookie("old", domain: ".douyin.com", expires: now.addingTimeInterval(-60)),
        cookie("secure", domain: ".douyin.com", secure: true),
    ]
    let https = try #require(URL(string: "https://v3.douyin.com/video/clip.mp4"))
    #expect(GuestCookies.header(for: https, from: cookies, now: now) == "site=v; exact=v; secure=v")
    let http = try #require(URL(string: "http://v3.douyin.com/video/clip.mp4"))
    #expect(GuestCookies.header(for: http, from: cookies, now: now) == "site=v; exact=v")
    let elsewhere = try #require(URL(string: "https://cdn.unrelated.net/clip.mp4"))
    #expect(GuestCookies.header(for: elsewhere, from: cookies, now: now) == nil)
}

// MARK: HTTP

@Test func parsesRequestHeads() throws {
    let head = Data("GET /api/media/12345678?code=ab12&x=1 HTTP/1.1\r\nHost: Mac.local:8787\r\nrange:  bytes=0-1\r\n".utf8)
    let request = try #require(HTTPRequest.parse(head))
    #expect(request.method == "GET")
    #expect(request.path == "/api/media/12345678")
    #expect(request.query("code") == "ab12")
    #expect(request.header("Range") == "bytes=0-1")
    #expect(HTTPRequest.parse(Data("nonsense".utf8)) == nil)
    #expect(HTTPRequest.parse(Data("GET http://elsewhere/ HTTP/1.1".utf8)) == nil)
}

private let body = Data(String(repeating: "0123456789", count: 100).utf8)
private let videoID = "1234567890123456789"

private struct FakeGuest: GuestSource {
    let mediaURL: URL
    var fails = false
    var delay: Duration = .zero

    func fetch() async throws -> [GuestVideo] {
        try await Task.sleep(for: delay)
        if fails { throw GuestUnavailable("Guest access unavailable") }
        return [GuestVideo(id: videoID, title: "Title", author: "Creator", mediaURL: mediaURL)]
    }

    func playback(id: String) async throws -> PlaybackRequest {
        guard id == videoID else { throw GuestUnavailable("Unknown video") }
        return PlaybackRequest(url: mediaURL, headers: ["Referer": "https://www.douyin.com/", "Cookie": "guest=1"])
    }

    func creatorVideos(creatorID: String) async throws -> [CreatorListing] {
        guard creatorID == creatorIdentifier else { throw GuestUnavailable("Creator unavailable") }
        return [CreatorListing(id: videoID, title: "Title", coverURL: URL(string: "https://img.example/cover.png"), duration: 42)]
    }

    func video(id: String) async throws -> GuestVideo {
        guard id == videoID else { throw GuestUnavailable("Video unavailable") }
        return GuestVideo(id: videoID, title: "Title", author: "Creator",
                          mediaURL: URL(string: "https://video.example/play?video_id=abc")!, authorID: creatorIdentifier)
    }

    func comments(videoID requestedID: String, parentID: String?, cursor: Int) async throws -> CommentPage {
        guard requestedID == videoID, !fails else { throw GuestUnavailable("Comments unavailable") }
        let comment = VideoComment(id: "123456789\(cursor)", author: "作者", text: parentID ?? "评论", replyCount: 2)
        return CommentPage(comments: [comment], nextCursor: cursor == 0 ? 5 : nil)
    }
}

private let creatorIdentifier = "MS4wLjABAAAA_example-creator_0123456789"

/// A stand-in video server with byte ranges. It refuses requests that lack the guest session's headers.
private func startOrigin(contentType: String = "video/mp4") async throws -> (HTTPListener, UInt16) {
    let origin = try HTTPListener(port: 0, loopbackOnly: true) { request, exchange in
        guard request.header("Referer") == "https://www.douyin.com/", request.header("Cookie") == "guest=1" else {
            await exchange.respond(status: 401, message: "missing guest headers")
            return
        }
        var data = body
        var status = 200
        var headers = [("Content-Type", contentType), ("Accept-Ranges", "bytes")]
        if let range = request.header("Range"), let match = range.wholeMatch(of: /bytes=(\d+)-(\d*)/) {
            let start = Int(match.1) ?? 0
            let end = Int(match.2) ?? body.count - 1
            guard start < body.count else {
                await exchange.respond(status: 416, message: "out of range")
                return
            }
            data = body.subdata(in: start..<min(end, body.count - 1) + 1)
            status = 206
            headers.append(("Content-Range", "bytes \(start)-\(start + data.count - 1)/\(body.count)"))
        }
        headers.append(("Content-Length", "\(data.count)"))
        try? await exchange.sendHead(status: status, headers: headers)
        if request.method != "HEAD" { try? await exchange.send(data) }
    }
    return (origin, try await origin.start())
}

/// Runs `check` against a live bridge on a loopback port, backed by a fake guest and a local video origin.
private func withBridge(fails: Bool = false, delay: Duration = .zero, contentType: String = "video/mp4",
                        _ check: (_ base: String, _ mediaURL: URL) async throws -> Void) async throws {
    let (origin, originPort) = try await startOrigin(contentType: contentType)
    defer { origin.stop() }
    let mediaURL = URL(string: "http://127.0.0.1:\(originPort)/clip.mp4")!
    let server = BridgeServer(publicURL: "http://TVBridge.local:8787/", code: "ab123456",
                              guest: FakeGuest(mediaURL: mediaURL, fails: fails, delay: delay))
    let bridge = try HTTPListener(port: 0, loopbackOnly: true) { await server.handle($0, $1) }
    defer { bridge.stop() }
    try await check("http://127.0.0.1:\(try await bridge.start())", mediaURL)
}

private func get(_ address: String, method: String = "GET", headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: URL(string: address)!)
    request.httpMethod = method
    request.timeoutInterval = 5
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
    return (data, try #require(response as? HTTPURLResponse))
}

private func status(_ address: String, method: String = "GET", headers: [String: String] = [:]) async throws -> Int {
    try await get(address, method: method, headers: headers).1.statusCode
}

private func message(_ data: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
}

@Test func healthNeedsNoPairingButEverythingElseDoes() async throws {
    try await withBridge { base, _ in
        let (health, healthResponse) = try await get(base + "/health")
        #expect(healthResponse.statusCode == 200)
        #expect(String(decoding: health, as: UTF8.self).contains("anonymous"))
        for path in ["/api/feed", "/api/media/\(videoID)", "/api/media/\(videoID)?code=WRONG123", "/unknown"] {
            let status1 = try await status(base + path)
            #expect(status1 == 401)
        }
        let status2 = try await status(base + "/unknown?code=AB123456")
        #expect(status2 == 404)
        let status3 = try await status(base + "/api/feed", method: "POST", headers: ["X-Pairing-Code": "AB123456"])
        #expect(status3 == 405)
    }
}

@Test func commentPageKeepsReplyCountsAndRejectsRepeatedCursors() throws {
    let json = """
    {"status_code":0,"cursor":5,"has_more":1,"comments":[
      {"cid":"1234567890","text":"评论","user":{"nickname":"作者"},"reply_comment_total":12},
      {"cid":"1234567890","text":"重复"}
    ]}
    """
    let page = try #require(GuestCommentParser.page(jsonText: json, cursor: 0))
    #expect(page.comments == [VideoComment(id: "1234567890", author: "作者", text: "评论", replyCount: 12)])
    #expect(page.nextCursor == 5)
    #expect(GuestCommentParser.page(jsonText: json, cursor: 5) == nil)
    #expect(GuestCommentParser.page(jsonText: #"{"status_code":1,"has_more":0}"#, cursor: 0) == nil)
    #expect(GuestCommentParser.page(jsonText: #"{"status_code":0,"has_more":0,"comments":null}"#, cursor: 5)
        == CommentPage(comments: [], nextCursor: nil))
}

@Test func commentAndReplyRoutesRequirePairingAndUseTheirOwnCursor() async throws {
    try await withBridge { base, _ in
        let root = base + "/api/comments/\(videoID)"
        let parent = "9876543210"
        let headers = ["X-Pairing-Code": "AB123456"]
        #expect(try await status(root) == 401)
        #expect(try await status(root + "?cursor=-1", headers: headers) == 400)
        #expect(try await status(root + "/invalid/replies", headers: headers) == 400)
        #expect(try await status(root, method: "HEAD", headers: headers) == 405)

        let (list, firstResponse) = try await get(root, headers: headers)
        #expect(firstResponse.statusCode == 200)
        #expect(try JSONDecoder().decode(CommentPage.self, from: list).nextCursor == 5)

        let (replies, replyResponse) = try await get(root + "/\(parent)/replies?cursor=5", headers: headers)
        #expect(replyResponse.statusCode == 200)
        let page = try JSONDecoder().decode(CommentPage.self, from: replies)
        #expect(page.nextCursor == nil)
        #expect(page.comments.first?.text == parent)
        #expect(page.comments.first?.id == "1234567895")
    }
}

@Test func feedEntryOffersAnEncryptedDirectAddressAlongsideTheRelay() {
    let secure = GuestVideo(id: videoID, title: "Title", author: "Creator",
                            mediaURL: URL(string: "https://video.example/clip.mp4?sig=1")!)
    let entry = secure.publicEntry(base: "http://TVBridge.local:8787", code: "AB123456")
    #expect(entry["directURL"] == "https://video.example/clip.mp4?sig=1")
    #expect(entry["playbackURL"] == "http://TVBridge.local:8787/api/media/\(videoID)?code=AB123456")
    let plain = GuestVideo(id: videoID, title: "Title", author: "Creator",
                           mediaURL: URL(string: "http://video.example/clip.mp4")!)
    #expect(plain.publicEntry(base: "http://TVBridge.local:8787", code: "AB123456")["directURL"] == nil)
}

@Test func feedRelayAddressUsesPublicOriginAndOmitsAnUnencryptedMediaAddress() async throws {
    try await withBridge { base, mediaURL in
        let (data, response) = try await get(base + "/api/feed", headers: ["X-Pairing-Code": "ab123456"])
        #expect(response.statusCode == 200)
        let page = try #require(try JSONSerialization.jsonObject(with: data) as? [String: [[String: String]]])
        #expect(page["videos"]?.first?["playbackURL"] == "http://TVBridge.local:8787/api/media/\(videoID)?code=AB123456")
        #expect(page["videos"]?.first?["sourceURL"] == "https://www.douyin.com/video/\(videoID)")
        #expect(!String(decoding: data, as: UTF8.self).contains(mediaURL.host!  + ":\(mediaURL.port!)"))
    }
}

@Test func relayPreservesByteRangeForAVPlayer() async throws {
    try await withBridge { base, _ in
        let (data, response) = try await get(base + "/api/media/\(videoID)?code=AB123456", headers: ["Range": "bytes=10-29"])
        #expect(response.statusCode == 206)
        #expect(response.value(forHTTPHeaderField: "Content-Range") == "bytes 10-29/1000")
        #expect(response.value(forHTTPHeaderField: "Content-Type") == "video/mp4")
        #expect(data == body.subdata(in: 10..<30))
    }
}

@Test func relayServesFullVideoAndAnswersHead() async throws {
    try await withBridge { base, _ in
        let (data, response) = try await get(base + "/api/media/\(videoID)?code=AB123456")
        #expect(response.statusCode == 200)
        #expect(data == body)
        let (empty, head) = try await get(base + "/api/media/\(videoID)?code=AB123456", method: "HEAD")
        #expect(head.statusCode == 200)
        #expect(head.value(forHTTPHeaderField: "Content-Length") == "1000")
        #expect(empty.isEmpty)
    }
}

@Test func relayRejectsMultipleRangesUnknownVideosAndBadRanges() async throws {
    try await withBridge { base, _ in
        let status4 = try await status(base + "/api/media/\(videoID)?code=AB123456", headers: ["Range": "bytes=1-2,4-5"])
        #expect(status4 == 416)
        let status5 = try await status(base + "/api/media/\(videoID)?code=AB123456", headers: ["Range": "bytes=5000-"])
        #expect(status5 == 416)
        let status6 = try await status(base + "/api/media/9999999999?code=AB123456")
        #expect(status6 == 410)
    }
}

@Test func relayRefusesNonVideoResponses() async throws {
    try await withBridge(contentType: "text/html") { base, _ in
        let (data, response) = try await get(base + "/api/media/\(videoID)?code=AB123456")
        #expect(response.statusCode == 502)
        #expect(message(data) == "Douyin returned an unsupported video format.")
    }
}

@Test func unavailableGuestFeedReturnsActionableError() async throws {
    try await withBridge(fails: true) { base, _ in
        let (data, response) = try await get(base + "/api/feed", headers: ["X-Pairing-Code": "AB123456"])
        #expect(response.statusCode == 503)
        #expect(message(data) == "Guest access unavailable")
    }
}

@Test func secondFeedRequestWhileLoadingIsToldToWait() async throws {
    try await withBridge(delay: .milliseconds(600)) { base, _ in
        async let first = get(base + "/api/feed", headers: ["X-Pairing-Code": "AB123456"])
        try await Task.sleep(for: .milliseconds(200))
        let second = try await get(base + "/api/feed", headers: ["X-Pairing-Code": "AB123456"])
        #expect(second.1.statusCode == 409)
        let firstStatus = try await first.1.statusCode
        #expect(firstStatus == 200)
    }
}

@Test func pairingCodeCanBeReplaced() async throws {
    let server = BridgeServer(publicURL: "http://TVBridge.local:8787", code: "AB123456",
                              guest: FakeGuest(mediaURL: URL(string: "http://127.0.0.1:1/clip.mp4")!))
    let bridge = try HTTPListener(port: 0, loopbackOnly: true) { await server.handle($0, $1) }
    defer { bridge.stop() }
    let base = "http://127.0.0.1:\(try await bridge.start())"
    server.code = "cd789012"
    let status7 = try await status(base + "/api/feed", headers: ["X-Pairing-Code": "AB123456"])
    #expect(status7 == 401)
    let status8 = try await status(base + "/api/feed", headers: ["X-Pairing-Code": "CD789012"])
    #expect(status8 == 200)
}

@Test func reportsAPortThatIsAlreadyTaken() async throws {
    let first = try HTTPListener(port: 0, loopbackOnly: true) { _, exchange in await exchange.respond(status: 200, message: "first") }
    defer { first.stop() }
    let port = try await first.start()
    let second = try HTTPListener(port: port, loopbackOnly: true) { _, exchange in await exchange.respond(status: 200, message: "second") }
    await #expect(throws: (any Error).self) { _ = try await second.start() }
}

@Test func keepsTheCreatorIdentifierFromFeedData() {
    func video(secUID: Any?) -> [String: Any] {
        var author: [String: Any] = ["nickname": "Creator"]
        author["sec_uid"] = secUID
        return ["aweme_id": videoID, "desc": "Title", "author": author,
                "video": ["play_addr": ["url_list": ["https://cdn.example/clip.mp4"]]]]
    }
    #expect(GuestFeedParser.extract(from: video(secUID: creatorIdentifier)).first?.authorID == creatorIdentifier)
    // Anything that is not a plain identifier never reaches an address.
    for unusable: Any? in [nil, "", "short", "has spaces in it, which is not allowed", "../../etc/passwd/aaaaaaaaaaaa", 42] {
        #expect(GuestFeedParser.extract(from: video(secUID: unusable)).first?.authorID == nil)
    }
}

@Test func readsACreatorsPublicList() {
    let text = """
    {"aweme_list": [
      {"aweme_id": "7000000000000000001", "desc": "First", "video": {"duration": 179,
        "cover": {"url_list": ["http://img.example/plain.png", "https://img.example/a.png"]}}},
      {"aweme_id": "7000000000000000002", "desc": "", "video": {"cover": {"url_list": []}}},
      {"aweme_id": "7000000000000000003", "desc": "Pictures", "images": [{"uri": "x"}], "video": {}},
      {"aweme_id": "7000000000000000001", "desc": "Repeat", "video": {}},
      {"aweme_id": "not-a-video", "video": {}}
    ], "has_more": true}
    """
    let listings = CreatorListParser.extract(jsonText: text)
    #expect(listings == [
        CreatorListing(id: "7000000000000000001", title: "First", coverURL: URL(string: "https://img.example/a.png"), duration: 179),
        CreatorListing(id: "7000000000000000002", title: "Douyin video"),
    ])
    #expect(CreatorListParser.extract(jsonText: "{\"videos\": []}").isEmpty)
    #expect(CreatorListParser.extract(jsonText: "not json").isEmpty)
}

@Test func servesACreatorsListAndOneOfTheirVideos() async throws {
    try await withBridge { base, _ in
        let pairing = ["X-Pairing-Code": "AB123456"]
        let (listData, listResponse) = try await get(base + "/api/creator/" + creatorIdentifier, headers: pairing)
        #expect(listResponse.statusCode == 200)
        let list = try #require(try JSONSerialization.jsonObject(with: listData) as? [String: [[String: Any]]])
        #expect(list["videos"]?.first?["id"] as? String == videoID)
        #expect(list["videos"]?.first?["coverURL"] as? String == "https://img.example/cover.png")
        #expect(list["videos"]?.first?["duration"] as? Int == 42)

        let (videoData, videoResponse) = try await get(base + "/api/video/" + videoID, headers: pairing)
        #expect(videoResponse.statusCode == 200)
        let entry = try #require((try JSONSerialization.jsonObject(with: videoData) as? [String: [String: String]])?["video"])
        #expect(entry["directURL"] == "https://video.example/play?video_id=abc")
        #expect(entry["playbackURL"] == "http://TVBridge.local:8787/api/media/\(videoID)?code=AB123456")
        #expect(entry["authorID"] == creatorIdentifier)

        let unpaired = try await status(base + "/api/creator/" + creatorIdentifier)
        #expect(unpaired == 401)
        let unknownCreator = try await status(base + "/api/creator/MS4wLjABAAAA_someone-else_0123456789", headers: pairing)
        #expect(unknownCreator == 503)
        let badCreator = try await status(base + "/api/creator/bad%20id", headers: pairing)
        #expect(badCreator == 404)
        let unknownVideo = try await status(base + "/api/video/9999999999", headers: pairing)
        #expect(unknownVideo == 503)
    }
}

@Test func aVideoThatWaitedTooLongIsNoLongerFresh() {
    let now = Date()
    #expect(GuestFreshness.isFresh(seen: now.addingTimeInterval(-60), now: now))
    #expect(!GuestFreshness.isFresh(seen: now.addingTimeInterval(-GuestFreshness.limit), now: now))
    #expect(!GuestFreshness.isFresh(seen: .distantPast, now: now))
}
