import AVFoundation
import Combine
import DouyinFeed
import SwiftUI

private enum TVTheme {
    static let background = Color(red: 0.075, green: 0.114, blue: 0.173)
    static let secondary = Color(red: 0.667, green: 0.725, blue: 0.792)
    static let accent = Color(red: 0.537, green: 0.851, blue: 0.812)
}

struct FeedView: View {
    @StateObject private var feed = FeedModel()
    @StateObject private var playback = PlaybackModel()
    @StateObject private var follows = FollowStore()
    @AppStorage("bridgeAddress") private var address = ""
    @AppStorage("bridgeCode") private var code = ""
    @AppStorage("autoplayNext") private var autoplayNext = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var creatorShown: FeedModel.Creator?
    // Launching with `-startFollowing YES` opens the Following screen, for checks in the simulator.
    @State private var showFollowing = UserDefaults.standard.bool(forKey: "startFollowing")
    // Launching with `-startFullScreen YES` opens straight into full screen, for checks in the simulator.
    @State private var fullScreen = UserDefaults.standard.bool(forKey: "startFullScreen")
    @State private var commentsShown = false
    @State private var restorePlaybackFocus = false
    @State private var attemptedAutomaticRefresh = false
    @FocusState private var focused: Control?
    private enum Control: Hashable { case previous, play, next, settings, fullscreen, comments }

    var body: some View {
        ZStack {
            TVTheme.background.ignoresSafeArea()
            if fullScreen {
                PlayerSurface(player: playback.player).ignoresSafeArea()
                VStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(feed.current?.author ?? "Guest recommendations")
                                .font(.system(size: 22, weight: .semibold)).foregroundStyle(TVTheme.accent)
                            Spacer()
                            Text(feed.current != nil && !feed.isDemo
                                 ? "← → Skip     ↑ Previous     ↓ Next     Hold Select: comments     Menu: back"
                                 : "← → Skip     ↑ Previous     ↓ Next     Menu: back")
                                .font(.system(size: 20)).foregroundStyle(.white.opacity(0.8))
                                .opacity(commentsShown ? 0 : 1)
                        }
                        if let title = feed.current?.title, !title.isEmpty {
                            Text(title).font(.system(size: 26, weight: .medium)).lineLimit(2)
                        }
                        PlaybackProgressBar(clock: playback.clock).padding(.top, 4)
                    }
                    // The bar is light so the video shows through; the shadow keeps text readable on bright scenes.
                    .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
                    .padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 30)
                    .background(.black.opacity(0.4))
                }.allowsHitTesting(false)
                if !commentsShown {
                    Color.clear.focusable().focused($focused, equals: .fullscreen)
                        .accessibilityLabel("Full-screen player")
                        .gesture(LongPressGesture(minimumDuration: 0.55).exclusively(before: TapGesture())
                            .onEnded { gesture in
                                switch gesture {
                                case .first: showComments()
                                case .second: togglePlayback()
                                }
                            })
                        .onMoveCommand { direction in
                            switch direction {
                            case .up: feed.previous()
                            case .down: Task { await advance() }
                            case .left: playback.skip(forward: false)
                            case .right: playback.skip(forward: true)
                            @unknown default: break
                            }
                        }
                        .onExitCommand { fullScreen = false; focused = .play }
                }
            } else {
                mainLayout.disabled(commentsShown).accessibilityHidden(commentsShown)
            }
            if feed.isLoading || (playback.isBuffering && playback.error == nil) {
                ProgressView(feed.isLoading ? "Loading guest recommendations…" : "Buffering…")
                    .padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .allowsHitTesting(false)
            }
            if commentsShown, let video = feed.current {
                GeometryReader { geometry in
                    CommentsPanel { parentID, cursor in
                        try await feed.comments(videoID: video.id, parentID: parentID, cursor: cursor)
                    } close: {
                        closeComments()
                    }
                    .id(video.id)
                    .frame(width: geometry.size.width * 0.41,
                           height: max(0, geometry.size.height - (fullScreen ? 134 : 118)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, fullScreen ? 24 : 62)
                    .padding(.top, fullScreen ? 12 : 38)
                }
            }
        }
        .onPlayPauseCommand(perform: togglePlayback)
        .sheet(isPresented: $showSettings) {
            BridgeSettingsView(address: $address, code: $code, autoplayNext: $autoplayNext) {
                showSettings = false
                attemptedAutomaticRefresh = false
                Task { await feed.connect(address: address, code: code) }
            }
        }
        .fullScreenCover(item: $creatorShown) { creator in
            CreatorView(creator: creator, feed: feed, follows: follows) { creatorShown = nil }
        }
        .fullScreenCover(isPresented: $showFollowing) {
            FollowingView(follows: follows, feed: feed) { showFollowing = false }
        }
        .task {
            if !address.isEmpty { await feed.connect(address: address, code: code) }
            // Launching with `-startCreator grid` opens the first video's creator, and `-startCreator play`
            // also starts that creator's first video, for checks in the simulator.
            if UserDefaults.standard.string(forKey: "startCreator") != nil, let video = feed.current, let id = video.authorID {
                creatorShown = FeedModel.Creator(id: id, name: video.author)
            }
        }
        .task(id: commentsShown) {
            guard !commentsShown, restorePlaybackFocus else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            focused = fullScreen ? .fullscreen : .comments
            restorePlaybackFocus = false
        }
        .task(id: isUncovered) {
            guard isUncovered else { return }
            await recoverPlaybackAutomatically()
            while !Task.isCancelled {
                if playback.error == nil { await feed.refreshUpcoming() }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .onChange(of: feed.current?.id) { _, _ in
            if commentsShown { closeComments() }
            playback.load(feed.current)
        }
        .onChange(of: scenePhase) { _, _ in playback.setActive(isUncovered) }
        .onChange(of: showSettings) { _, _ in playback.setActive(isUncovered) }
        .onChange(of: creatorShown) { _, _ in playback.setActive(isUncovered) }
        .onChange(of: showFollowing) { _, _ in playback.setActive(isUncovered) }
        .onChange(of: playback.error) { _, error in
            if error != nil { Task { await recoverPlaybackAutomatically() } }
        }
        .onChange(of: playback.hasPlayedThisVideo) { _, played in
            if played { attemptedAutomaticRefresh = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === playback.player.currentItem else { return }
            if autoplayNext { Task { await advance() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
            if let item = note.object as? AVPlayerItem { playback.interrupted(item) }
        }
    }

    /// Playback pauses while settings or a creator's page covers the player.
    private var isUncovered: Bool {
        scenePhase == .active && !showSettings && creatorShown == nil && !showFollowing
    }

    private var mainLayout: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Douyin TV").font(.system(size: 34, weight: .bold, design: .rounded))
                    Spacer()
                    Label(feed.isDemo ? "Playback sample" : "Guest recommendations", systemImage: "person.crop.circle")
                        .font(.system(size: 23)).foregroundStyle(TVTheme.secondary)
                        .opacity(commentsShown ? 0 : 1)
                }
                HStack(spacing: 42) {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(feed.creator?.name ?? "For you").font(.system(size: 64, weight: .bold, design: .rounded))
                            .lineLimit(2).minimumScaleFactor(0.6)
                        Text(feed.creator == nil ? "No account needed." : "This creator's videos.")
                            .font(.system(size: 26)).foregroundStyle(TVTheme.accent)
                        Spacer(minLength: 20)
                        if let current = feed.current {
                            Text(current.author).font(.system(size: 24, weight: .semibold)).foregroundStyle(TVTheme.accent)
                            Text(current.title).font(.system(size: 30, weight: .medium)).lineLimit(5)
                            if feed.isDemo {
                                Text("Apple test stream. Connect to your Mac to watch Douyin recommendations.")
                                    .font(.system(size: 21)).foregroundStyle(TVTheme.secondary)
                            }
                            controls
                            creatorControls(for: current)
                        } else {
                            Text("Douyin, on your TV.").font(.system(size: 32, weight: .medium))
                            Text("Open Douyin TV Companion on your Mac, then connect to start watching anonymous recommendations.")
                                .font(.system(size: 25)).foregroundStyle(TVTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Connect to Mac", systemImage: "tv.and.hifispeaker.fill") { showSettings = true }
                            Button("Try playback sample", systemImage: "play.rectangle") { feed.useDemo() }
                                .font(.system(size: 22))
                        }
                        if let message = feed.message ?? playback.error {
                            Text(message).font(.system(size: 21)).foregroundStyle(.orange).lineLimit(4)
                            Button(playback.error != nil && feed.canRefreshRecommendations ? "Load fresh videos" : "Try again",
                                   systemImage: "arrow.clockwise") {
                                if playback.error != nil { togglePlayback() }
                                else { Task { await advance() } }
                            }
                            .font(.system(size: 22))
                            .disabled(feed.isLoading)
                        }
                        Spacer(minLength: 12)
                        HStack(spacing: 20) {
                            if feed.isConnected {
                                Button("Following", systemImage: "person.2") { showFollowing = true }
                            }
                            Button("Settings", systemImage: "gearshape") { showSettings = true }
                                .focused($focused, equals: .settings)
                        }
                        .font(.system(size: 22))
                    }.frame(width: geometry.size.width * 0.34, alignment: .leading)
                    VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18).fill(.black.opacity(0.45))
                        if feed.current != nil {
                            PlayerSurface(player: playback.player).clipShape(RoundedRectangle(cornerRadius: 18))
                        } else {
                            VStack(spacing: 24) {
                                Image(systemName: "play.tv").font(.system(size: 92, weight: .ultraLight))
                                Text("Your next watch is waiting.").font(.system(size: 27))
                            }.foregroundStyle(TVTheme.secondary)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if feed.current != nil {
                            HStack(spacing: 18) {
                                if !feed.isDemo {
                                    Button("Comments", systemImage: "text.bubble", action: showComments)
                                        .focused($focused, equals: .comments)
                                }
                                Button("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                                    fullScreen = true
                                    focused = .fullscreen
                                }
                            }.font(.system(size: 21)).padding(20)
                                .opacity(commentsShown ? 0 : 1)
                        }
                    }
                    if feed.current != nil { PlaybackProgressBar(clock: playback.clock) }
                    }
                }
            }.padding(.horizontal, 62).padding(.vertical, 38)
        }
    }

    private var controls: some View {
        HStack(spacing: 20) {
            Button { feed.previous() } label: { Image(systemName: "backward.end.fill") }
                .accessibilityLabel("Previous video").disabled(!feed.canGoBack || feed.isLoading)
                .focused($focused, equals: .previous)
            Button(action: togglePlayback) { Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill") }
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                .focused($focused, equals: .play)
            Button { Task { await advance() } } label: { Image(systemName: "forward.end.fill") }
                .accessibilityLabel("Next video").disabled(feed.isLoading)
                .focused($focused, equals: .next)
        }
    }

    @ViewBuilder
    private func creatorControls(for current: FeedVideo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = current.authorID {
                HStack(spacing: 20) {
                    Button(feed.creator == nil ? "More from this creator" : "All videos",
                           systemImage: "person.crop.rectangle.stack") {
                        creatorShown = FeedModel.Creator(id: id, name: feed.creator?.name ?? current.author)
                    }
                    FollowButton(follows: follows, id: id, name: feed.creator?.name ?? current.author)
                }
            }
            if feed.creator != nil {
                Button("Back to For you", systemImage: "arrow.uturn.backward") { feed.returnToFeed() }
            }
        }
        .font(.system(size: 21))
    }

    private func advance() async {
        guard !feed.isLoading else { return }
        attemptedAutomaticRefresh = false
        if feed.isDemo { await playback.player.seek(to: .zero); playback.setActive(true) }
        else { await feed.next() }
    }

    private func togglePlayback() {
        if playback.error == nil {
            playback.toggle()
        } else if feed.canRefreshRecommendations, let id = feed.current?.id {
            Task { await feed.replaceFailedRecommendations(videoID: id) }
        } else {
            playback.retry()
        }
    }

    private func recoverPlaybackAutomatically() async {
        guard isUncovered, playback.wantsPlayback, playback.error != nil,
              feed.canRefreshRecommendations, !feed.isLoading,
              !attemptedAutomaticRefresh, let id = feed.current?.id else { return }
        attemptedAutomaticRefresh = true
        await feed.replaceFailedRecommendations(videoID: id)
    }

    private func showComments() {
        guard feed.current != nil, !feed.isDemo else { return }
        commentsShown = true
    }

    private func closeComments() {
        restorePlaybackFocus = true
        commentsShown = false
    }
}

/// Elapsed time, a bar, and the video's length.
private struct PlaybackProgressBar: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        HStack(spacing: 18) {
            Text(Self.label(clock.elapsed))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(TVTheme.accent).frame(width: geometry.size.width * clock.fraction)
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.5), value: clock.fraction)
            Text(clock.duration > 0 ? Self.label(clock.duration) : "--:--")
        }
        .font(.system(size: 20).monospacedDigit())
        .foregroundStyle(.white.opacity(0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(clock.duration > 0
            ? "\(Self.label(clock.elapsed)) of \(Self.label(clock.duration))" : Self.label(clock.elapsed))
    }

    /// 4:07, or 1:02:45 for videos of an hour or more.
    static func label(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
