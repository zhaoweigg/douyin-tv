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

    func connect(address: String, code: String) async {
        do {
            let configuration = try BridgeConfiguration(address: address, code: code)
            generation += 1
            client = BridgeClient(configuration: configuration)
            videos = []
            received = [:]
            index = 0
            isDemo = false
            leaveCreator()
            await loadMore()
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
        // After a long pause the videos still waiting have expired addresses; ask for new ones.
        if !isDemo { videos = FeedFreshness.droppingStaleUpcoming(videos, after: index, received: received) }
        if index + 1 < videos.count { index += 1; return }
        if isDemo { index = (index + 1) % videos.count; return }
        let previousCount = videos.count
        await loadMore()
        if videos.count > previousCount { index += 1 }
        // Bound history while retaining the current item and recent previous videos.
        if index > 40 { videos.removeFirst(20); index -= 20 }
        let kept = Set(videos.map(\.id))
        received = received.filter { kept.contains($0.key) }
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
        generation += 1
        isLoading = false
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

    func loadMore() async {
        guard let client else { return }
        let requestGeneration = generation
        isLoading = true
        message = nil
        defer { if generation == requestGeneration { isLoading = false } }
        do {
            let page = try await client.fetch()
            guard generation == requestGeneration else { return }
            let known = Set(videos.map(\.id))
            let additions = page.videos.filter { !known.contains($0.id) }
            videos.append(contentsOf: additions)
            let now = Date()
            for video in additions { received[video.id] = now }
            if additions.isEmpty {
                message = "No new guest videos arrived. Try again or check Douyin TV Companion on your Mac."
            }
        } catch {
            guard generation == requestGeneration else { return }
            message = error.localizedDescription
        }
    }

    func useDemo() {
        generation += 1
        client = nil
        isLoading = false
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
    private var observation: NSKeyValueObservation?
    private var playerObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var seekTarget: Double?
    private var lastSkip: (forward: Bool, at: ContinuousClock.Instant, run: Int)?
    private var wantsPlayback = true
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
            }
        }
        playerObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            let hasItem = player.currentItem != nil
            Task { @MainActor [weak self] in
                self?.isPlaying = status == .playing
                self?.isBuffering = hasItem && status == .waitingToPlayAtSpecifiedRate
            }
        }
    }

    func load(_ video: FeedVideo?) {
        observation = nil
        error = nil
        player.pause()
        clock.elapsed = 0
        clock.duration = 0
        seekTarget = nil
        lastSkip = nil
        guard let video else {
            player.replaceCurrentItem(with: nil)
            isBuffering = false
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
        let item = AVPlayerItem(url: url)
        let identity = ObjectIdentifier(item)
        observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let position = item.currentTime()
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem.map(ObjectIdentifier.init) == identity else { return }
                if let fallback {
                    self.log.notice("The direct address could not play. Continuing through the Mac.")
                    self.start(fallback, fallback: nil, at: position)
                } else {
                    self.log.notice("The video could not play.")
                    self.error = "This video could not play. Try the next video or reconnect to your Mac."
                }
            }
        }
        player.replaceCurrentItem(with: item)
        if time.isNumeric && time.seconds > 0 { item.seek(to: time, completionHandler: nil) }
        if active && wantsPlayback { player.play() }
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
    }

    func setActive(_ value: Bool) {
        active = value
        if active && wantsPlayback { player.play() } else { player.pause() }
    }

    func retry() {
        guard let asset = player.currentItem?.asset else { return }
        error = nil
        let item = AVPlayerItem(asset: asset)
        observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor [weak self] in
                if failed { self?.error = "This video is unavailable. Try the next video." }
            }
        }
        player.replaceCurrentItem(with: item)
        wantsPlayback = true
        if active { player.play() }
    }
}
