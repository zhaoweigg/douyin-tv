import AVFoundation
import Combine
import DouyinFeed
import Foundation

@MainActor
final class FeedModel: ObservableObject {
    @Published private(set) var videos: [FeedVideo] = []
    @Published private(set) var index = 0
    @Published private(set) var isLoading = false
    @Published var message: String?
    @Published private(set) var isDemo = false
    private var client: BridgeClient?
    private var generation = 0

    var current: FeedVideo? { videos.indices.contains(index) ? videos[index] : nil }
    var canGoBack: Bool { index > 0 }
    var isConnected: Bool { client != nil }

    func connect(address: String, code: String) async {
        do {
            let configuration = try BridgeConfiguration(address: address, code: code)
            generation += 1
            client = BridgeClient(configuration: configuration)
            videos = []
            index = 0
            isDemo = false
            await loadMore()
        } catch { message = error.localizedDescription }
    }

    func next() async {
        guard !isLoading else { return }
        if index + 1 < videos.count { index += 1; return }
        if isDemo { index = (index + 1) % videos.count; return }
        let previousCount = videos.count
        await loadMore()
        if videos.count > previousCount { index += 1 }
        // Bound history while retaining the current item and recent previous videos.
        if index > 40 { videos.removeFirst(20); index -= 20 }
    }

    func previous() { if canGoBack && !isLoading { index -= 1 } }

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
            if additions.isEmpty {
                message = "No new guest videos arrived. Try again or check the bridge."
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
        index = 0
        videos = [FeedVideo(
            id: "apple-bipbop", title: "A quick playback check", author: "Apple HLS sample",
            playbackURL: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8")!
        )]
    }
}

@MainActor
final class PlaybackModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var error: String?
    private var observation: NSKeyValueObservation?
    private var playerObservation: NSKeyValueObservation?
    private var wantsPlayback = true
    private var active = true

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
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
        guard let video else {
            player.replaceCurrentItem(with: nil)
            isBuffering = false
            return
        }
        let item = AVPlayerItem(url: video.playbackURL)
        observation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor [weak self] in
                if failed { self?.error = "This video could not play. Try the next video or reconnect the bridge." }
            }
        }
        player.replaceCurrentItem(with: item)
        wantsPlayback = true
        if active { player.play() }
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
