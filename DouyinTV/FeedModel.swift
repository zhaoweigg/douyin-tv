import AVFoundation
import Combine
import DouyinFeed
import Foundation
import os

@MainActor
final class FeedModel: ObservableObject {
    @Published private(set) var videos: [FeedVideo] = []
    @Published private(set) var index = 0
    @Published private(set) var isLoading = false
    @Published var message: String?
    @Published private(set) var isDemo = false
    /// Set while playing one creator's videos; previous and next then move through their list.
    @Published private(set) var creator: Creator?
    private var client: BridgeClient?
    private var generation = 0
    private var recommendationRequest: Task<String?, Never>?
    private var creatorListings: [CreatorVideo] = []
    private var creatorIndex = 0
    private var savedFeed: (videos: [FeedVideo], index: Int)?
    /// When each recommendation arrived from the Mac.
    private var received: [String: Date] = [:]

    struct Creator: Identifiable, Equatable {
        let id: String
        let name: String
    }

    var current: FeedVideo? { videos.indices.contains(index) ? videos[index] : nil }
    var canGoBack: Bool { creator != nil ? creatorIndex > 0 : index > 0 }
    var isConnected: Bool { client != nil }
    var canRefreshRecommendations: Bool { client != nil && creator == nil }

    func comments(videoID: String, parentID: String?, cursor: Int) async throws -> CommentPage {
        guard let client else { throw FeedError.unavailable("Connect to your Mac first.") }
        return try await client.comments(videoID: videoID, parentID: parentID, cursor: cursor)
    }

    func connect(address: String, code: String) async {
        do {
            let configuration = try BridgeConfiguration(address: address, code: code)
            cancelRecommendationRequest()
            client = BridgeClient(configuration: configuration)
            videos = []
            received = [:]
            index = 0
            isDemo = false
            leaveCreator()
            await loadRecommendations()
        } catch { message = error.localizedDescription }
    }

    func next() async {
        guard !isLoading else { return }
        if creator != nil {
            if creatorIndex + 1 < creatorListings.count {
                await playCreatorVideo(at: creatorIndex + 1)
            } else {
                message = "That was the last of this creator's videos that Douyin shows to guests."
            }
            return
        }
        if isDemo { index = (index + 1) % videos.count; return }
        dropStaleUpcoming()
        if index + 1 < videos.count {
            message = nil
            index += 1
            return
        }
        await loadRecommendations(advance: true)
    }

    /// Refill between videos or after returning to the app, without interrupting playback.
    func refreshUpcoming(now: Date = Date()) async {
        guard canRefreshRecommendations, !isLoading, current != nil else { return }
        dropStaleUpcoming(now: now)
        guard index + 1 >= videos.count else { return }
        _ = await fetchRecommendations()
    }

    func replaceFailedRecommendations(videoID: String) async {
        guard canRefreshRecommendations, !isLoading, current?.id == videoID else { return }
        // The remaining addresses came from the same queue. Ask for another page before playing them.
        if index + 1 < videos.count { videos.removeSubrange((index + 1)...) }
        await loadRecommendations(advance: true)
    }

    private func dropStaleUpcoming(now: Date = Date()) {
        let fresh = FeedFreshness.droppingStaleUpcoming(videos, after: index, received: received, now: now)
        if fresh.count != videos.count { videos = fresh }
    }

    func previous() {
        guard canGoBack && !isLoading else { return }
        if creator != nil {
            Task { await playCreatorVideo(at: creatorIndex - 1) }
        } else {
            index -= 1
        }
    }

    // MARK: A creator's videos

    func creatorVideos(_ creator: Creator) async throws -> [CreatorVideo] {
        guard let client else { throw FeedError.unavailable("Connect to your Mac first.") }
        return try await client.creator(id: creator.id).videos
    }

    /// Starts one of a creator's videos. Returns false, with `message` set, if it could not be opened.
    func play(_ listing: CreatorVideo, from listings: [CreatorVideo], creator: Creator) async -> Bool {
        guard let position = listings.firstIndex(of: listing) else { return false }
        if savedFeed == nil { savedFeed = (videos, index) }
        let earlier = (self.creator, creatorListings, creatorIndex)
        cancelRecommendationRequest()
        self.creator = creator
        creatorListings = listings
        if await playCreatorVideo(at: position) { return true }
        // Nothing started: stay where the viewer was.
        (self.creator, creatorListings, creatorIndex) = earlier
        if self.creator == nil { savedFeed = nil }
        return false
    }

    /// Goes back to the recommendations, at the video that was playing before.
    func returnToFeed() {
        guard creator != nil, let saved = savedFeed else { return }
        cancelRecommendationRequest()
        message = nil
        leaveCreator()
        videos = saved.videos
        index = saved.index
    }

    @discardableResult
    private func playCreatorVideo(at position: Int) async -> Bool {
        guard let client, let creator, creatorListings.indices.contains(position) else { return false }
        let requestGeneration = generation
        isLoading = true
        message = nil
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let listing = creatorListings[position]
            let resolved = try await client.video(id: listing.id)
            guard generation == requestGeneration else { return false }
            videos = [FeedVideo(id: listing.id, title: listing.title, author: creator.name,
                                playbackURL: resolved.playbackURL, directURL: resolved.directURL,
                                sourceURL: resolved.sourceURL, authorID: creator.id)]
            index = 0
            creatorIndex = position
            return true
        } catch {
            guard generation == requestGeneration else { return false }
            message = error.localizedDescription
            return false
        }
    }

    private func leaveCreator() {
        creator = nil
        creatorListings = []
        creatorIndex = 0
        savedFeed = nil
    }

    private func loadRecommendations(advance: Bool = false) async {
        guard canRefreshRecommendations else { return }
        let requestGeneration = generation
        let hasCurrentVideo = current != nil
        isLoading = true
        message = nil
        defer { if generation == requestGeneration { isLoading = false } }
        let problem = await fetchRecommendations()
        guard generation == requestGeneration else { return }
        message = problem
        if advance, hasCurrentVideo, index + 1 < videos.count { index += 1 }
        // Keep the current video and recent history.
        if index > 40 { videos.removeFirst(20); index -= 20 }
        let kept = Set(videos.map(\.id))
        received = received.filter { kept.contains($0.key) }
    }

    /// An automatic refill and a viewer pressing Next can share the same request.
    private func fetchRecommendations() async -> String? {
        if let recommendationRequest { return await recommendationRequest.value }
        guard let client else { return nil }
        let requestGeneration = generation
        let request = Task { @MainActor [weak self] () -> String? in
            guard let self else { return nil }
            defer { if generation == requestGeneration { recommendationRequest = nil } }
            do {
                let page = try await client.fetch()
                guard generation == requestGeneration else { return nil }
                let known = Set(videos.map(\.id))
                let additions = page.videos.filter { !known.contains($0.id) }
                guard !additions.isEmpty else {
                    return "No new guest videos arrived. Try again or check Douyin TV Companion on your Mac."
                }
                let now = Date()
                let kept = Set(videos.map(\.id))
                received = received.filter { kept.contains($0.key) }
                for video in additions { received[video.id] = now }
                videos.append(contentsOf: additions)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        recommendationRequest = request
        return await request.value
    }

    private func cancelRecommendationRequest() {
        generation += 1
        recommendationRequest?.cancel()
        recommendationRequest = nil
        isLoading = false
    }

    func useDemo() {
        cancelRecommendationRequest()
        client = nil
        isDemo = true
        message = nil
        leaveCreator()
        index = 0
        videos = [FeedVideo(
            id: "apple-bipbop", title: "A quick playback check", author: "Apple HLS sample",
            playbackURL: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8")!
        )]
    }
}

/// Where playback is in the current video. Kept apart from `PlaybackModel` so that only the
/// progress bar redraws as time passes.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var elapsed: Double = 0
    @Published fileprivate(set) var duration: Double = 0
    var fraction: Double { duration > 0 ? min(max(elapsed / duration, 0), 1) : 0 }
}

@MainActor
final class PlaybackModel: ObservableObject {
    let player = AVPlayer()
    let clock = PlaybackClock()
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var error: String?
    @Published private(set) var hasPlayedThisVideo = false
    private var observation: NSKeyValueObservation?
    private var playerObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var bufferingTimeout: Task<Void, Never>?
    private var fallbackURL: URL?
    private var seekTarget: Double?
    private var lastSkip: (forward: Bool, at: ContinuousClock.Instant, run: Int)?
    private(set) var wantsPlayback = true
    private var active = true
    // Which path a video took and whether it failed; never addresses or the pairing code.
    private let log = Logger(subsystem: "dev.douyintv.app", category: "playback")

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        // Launching with `-muted YES` silences playback, for checks in the simulator.
        player.isMuted = UserDefaults.standard.bool(forKey: "muted")
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 2), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let total = self.player.currentItem?.duration ?? .invalid
                // While a skip is still landing, show where it is going rather than where it was.
                self.clock.elapsed = self.seekTarget ?? (time.isNumeric ? max(time.seconds, 0) : 0)
                self.clock.duration = total.isNumeric ? total.seconds : 0
                if !self.hasPlayedThisVideo, self.player.timeControlStatus == .playing,
                   time.isNumeric, time.seconds >= 2 {
                    self.hasPlayedThisVideo = true
                }
            }
        }
        playerObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updatePlaybackState() }
        }
    }

    func load(_ video: FeedVideo?) {
        observation = nil
        error = nil
        hasPlayedThisVideo = false
        player.pause()
        clock.elapsed = 0
        clock.duration = 0
        seekTarget = nil
        lastSkip = nil
        guard let video else {
            fallbackURL = nil
            player.replaceCurrentItem(with: nil)
            updatePlaybackState()
            return
        }
        wantsPlayback = true
        // Stream straight from Douyin's video server when the Mac supplied that address.
        if let direct = video.directURL {
            log.notice("Playing directly from the video server.")
            start(direct, fallback: video.playbackURL)
        } else {
            log.notice("Playing through the Mac.")
            start(video.playbackURL, fallback: nil)
        }
    }

    /// Plays `url`. If it cannot play and `fallback` is set, continues from the same position there.
    private func start(_ url: URL, fallback: URL?, at time: CMTime = .zero) {
        bufferingTimeout?.cancel()
        bufferingTimeout = nil
        fallbackURL = fallback
        let item = AVPlayerItem(url: url)
        let identity = ObjectIdentifier(item)
        observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let position = item.currentTime()
            Task { @MainActor [weak self] in
                self?.playbackFailed(for: identity, at: position)
            }
        }
        player.replaceCurrentItem(with: item)
        if time.isNumeric && time.seconds > 0 { item.seek(to: time, completionHandler: nil) }
        if active && wantsPlayback { player.play() }
        updatePlaybackState()
    }

    func interrupted(_ item: AVPlayerItem) {
        playbackFailed(for: ObjectIdentifier(item), at: item.currentTime())
    }

    private func playbackFailed(for identity: ObjectIdentifier, at position: CMTime) {
        guard player.currentItem.map(ObjectIdentifier.init) == identity, error == nil else { return }
        if let fallbackURL {
            log.notice("The direct address could not play. Continuing through the Mac.")
            start(fallbackURL, fallback: nil, at: position)
        } else {
            log.notice("The video could not play.")
            error = "This video could not play. Try the next video or reconnect to your Mac."
            player.pause()
            updatePlaybackState()
        }
    }

    private func updatePlaybackState() {
        let status = player.timeControlStatus
        let playing = status == .playing
        if playing != isPlaying { isPlaying = playing }
        let buffering = player.currentItem != nil && active && wantsPlayback && error == nil
            && status == .waitingToPlayAtSpecifiedRate
        if buffering != isBuffering { isBuffering = buffering }
        guard buffering, let item = player.currentItem else {
            bufferingTimeout?.cancel()
            bufferingTimeout = nil
            return
        }
        guard bufferingTimeout == nil else { return }
        let identity = ObjectIdentifier(item)
        bufferingTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, let item = player.currentItem, ObjectIdentifier(item) == identity,
                  active, wantsPlayback, player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            playbackFailed(for: identity, at: item.currentTime())
        }
    }

    /// Skips back or forward in the current video. Quick repeated presses in one direction take
    /// bigger steps: 10 seconds, then 30, then 60.
    func skip(forward: Bool) {
        guard let item = player.currentItem, item.duration.isNumeric, item.duration.seconds > 0 else { return }
        let now = ContinuousClock.now
        var run = 1
        if let last = lastSkip, last.forward == forward, now - last.at < .seconds(1) { run = last.run + 1 }
        lastSkip = (forward, now, run)
        let step: Double = run > 8 ? 60 : run > 3 ? 30 : 10
        let from = seekTarget ?? player.currentTime().seconds
        let target = min(max(from + (forward ? step : -step), 0), max(item.duration.seconds - 2, 0))
        seekTarget = target
        clock.elapsed = target
        let tolerance = CMTime(seconds: 2, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                if finished, self?.seekTarget == target { self?.seekTarget = nil }
            }
        }
    }

    func toggle() {
        wantsPlayback.toggle()
        if wantsPlayback && active { player.play() } else { player.pause() }
        updatePlaybackState()
    }

    func setActive(_ value: Bool) {
        active = value
        if active && wantsPlayback { player.play() } else { player.pause() }
        updatePlaybackState()
    }

    func retry() {
        guard let asset = player.currentItem?.asset as? AVURLAsset else { return }
        error = nil
        wantsPlayback = true
        start(asset.url, fallback: nil)
    }
}
