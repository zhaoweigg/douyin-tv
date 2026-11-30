import AVFoundation
import Combine
import SwiftUI

private enum TVTheme {
    static let background = Color(red: 0.075, green: 0.114, blue: 0.173)
    static let secondary = Color(red: 0.667, green: 0.725, blue: 0.792)
    static let accent = Color(red: 0.537, green: 0.851, blue: 0.812)
}

struct FeedView: View {
    @StateObject private var feed = FeedModel()
    @StateObject private var playback = PlaybackModel()
    @AppStorage("bridgeAddress") private var address = ""
    @AppStorage("bridgeCode") private var code = ""
    @AppStorage("autoplayNext") private var autoplayNext = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var fullScreen = false
    @FocusState private var focused: Control?
    private enum Control: Hashable { case previous, play, next, settings, fullscreen }

    var body: some View {
        ZStack {
            TVTheme.background.ignoresSafeArea()
            if fullScreen {
                PlayerSurface(player: playback.player).ignoresSafeArea()
                VStack {
                    Spacer()
                    HStack {
                        Text(feed.current?.author ?? "Guest recommendations")
                        Spacer()
                        Text("↑ Previous     ↓ Next     Menu: back").foregroundStyle(TVTheme.secondary)
                    }
                    .font(.system(size: 22))
                    .padding(36)
                    .background(.black.opacity(0.65))
                }.allowsHitTesting(false)
                Color.clear.focusable().focused($focused, equals: .fullscreen)
                    .onTapGesture { playback.toggle() }
                    .onMoveCommand { direction in
                        if direction == .up { feed.previous() }
                        if direction == .down { Task { await advance() } }
                    }
                    .onExitCommand { fullScreen = false; focused = .play }
            } else {
                mainLayout
            }
            if feed.isLoading || playback.isBuffering {
                ProgressView(feed.isLoading ? "Loading guest recommendations…" : "Buffering…")
                    .padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .allowsHitTesting(false)
            }
        }
        .onPlayPauseCommand { playback.toggle() }
        .sheet(isPresented: $showSettings) {
            BridgeSettingsView(address: $address, code: $code, autoplayNext: $autoplayNext) {
                showSettings = false
                Task { await feed.connect(address: address, code: code) }
            }
        }
        .task {
            if !address.isEmpty { await feed.connect(address: address, code: code) }
        }
        .onChange(of: feed.current?.id) { _, _ in playback.load(feed.current) }
        .onChange(of: scenePhase) { _, phase in playback.setActive(phase == .active && !showSettings) }
        .onChange(of: showSettings) { _, showing in playback.setActive(!showing && scenePhase == .active) }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === playback.player.currentItem else { return }
            if autoplayNext { Task { await advance() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === playback.player.currentItem else { return }
            feed.message = "Playback was interrupted. Try again or skip to the next video."
        }
    }

    private var mainLayout: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Douyin TV").font(.system(size: 34, weight: .bold, design: .rounded))
                    Spacer()
                    Label(feed.isDemo ? "Playback sample" : "Guest recommendations", systemImage: "person.crop.circle")
                        .font(.system(size: 23)).foregroundStyle(TVTheme.secondary)
                }
                HStack(spacing: 42) {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("For you").font(.system(size: 64, weight: .bold, design: .rounded))
                        Text("No account needed.").font(.system(size: 26)).foregroundStyle(TVTheme.accent)
                        Spacer(minLength: 20)
                        if let current = feed.current {
                            Text(current.author).font(.system(size: 24, weight: .semibold)).foregroundStyle(TVTheme.accent)
                            Text(current.title).font(.system(size: 30, weight: .medium)).lineLimit(5)
                            if feed.isDemo {
                                Text("Apple test stream. Connect a bridge to watch Douyin recommendations.")
                                    .font(.system(size: 21)).foregroundStyle(TVTheme.secondary)
                            }
                            controls
                        } else {
                            Text("Douyin, on your TV.").font(.system(size: 32, weight: .medium))
                            Text("Connect the companion bridge on your computer to start watching anonymous recommendations.")
                                .font(.system(size: 25)).foregroundStyle(TVTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Connect bridge", systemImage: "tv.and.hifispeaker.fill") { showSettings = true }
                            Button("Try playback sample", systemImage: "play.rectangle") { feed.useDemo() }
                                .font(.system(size: 22))
                        }
                        if let message = playback.error ?? feed.message {
                            Text(message).font(.system(size: 21)).foregroundStyle(.orange).lineLimit(4)
                            Button("Try again", systemImage: "arrow.clockwise") {
                                if playback.error != nil { playback.retry() }
                                else { Task { await advance() } }
                            }.font(.system(size: 22))
                        }
                        Spacer(minLength: 12)
                        Button("Settings", systemImage: "gearshape") { showSettings = true }
                            .font(.system(size: 22)).focused($focused, equals: .settings)
                    }.frame(width: geometry.size.width * 0.34, alignment: .leading)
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
                            Button("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                                fullScreen = true
                                focused = .fullscreen
                            }.font(.system(size: 21)).padding(20)
                        }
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
            Button { playback.toggle() } label: { Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill") }
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                .focused($focused, equals: .play)
            Button { Task { await advance() } } label: { Image(systemName: "forward.end.fill") }
                .accessibilityLabel("Next video").disabled(feed.isLoading)
                .focused($focused, equals: .next)
        }
    }

    private func advance() async {
        if feed.isDemo { await playback.player.seek(to: .zero); playback.setActive(true) }
        else { await feed.next() }
    }
}
