import DouyinFeed
import SwiftUI

/// A creator's page: a grid of the videos Douyin's public page shows a guest. Choosing one
/// plays it, and previous and next then move through this creator's videos.
struct CreatorView: View {
    let creator: FeedModel.Creator
    @ObservedObject var feed: FeedModel
    @ObservedObject var follows: FollowStore
    let close: () -> Void

    @State private var videos: [CreatorVideo] = []
    @State private var problem: String?
    @State private var isLoading = true
    @State private var opening: String?
    @FocusState private var focusedVideo: String?

    private let columns = Array(repeating: GridItem(.fixed(300), spacing: 40), count: 5)

    var body: some View {
        ZStack {
            Color(red: 0.075, green: 0.114, blue: 0.173).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 30) {
                    Text(creator.name).font(.system(size: 52, weight: .bold, design: .rounded)).lineLimit(1)
                    Spacer()
                    FollowButton(follows: follows, id: creator.id, name: creator.name).font(.system(size: 22))
                }
                Text(subtitle).font(.system(size: 24)).foregroundStyle(Color(red: 0.667, green: 0.725, blue: 0.792))
                if isLoading {
                    Spacer()
                    ProgressView("Opening this creator's page…").frame(maxWidth: .infinity)
                    Spacer()
                } else if videos.isEmpty {
                    Spacer()
                    VStack(spacing: 24) {
                        Text(problem ?? "No videos to show.").font(.system(size: 26)).multilineTextAlignment(.center)
                        Button("Try again", systemImage: "arrow.clockwise") { Task { await load() } }
                    }.frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    if let problem {
                        Text(problem).font(.system(size: 22)).foregroundStyle(.orange).lineLimit(2)
                    }
                    ScrollView {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
                            ForEach(videos) { video in
                                Button { Task { await open(video) } } label: { card(video) }
                                    .buttonStyle(.card)
                                    .focused($focusedVideo, equals: video.id)
                                    .disabled(opening != nil)
                            }
                        }
                        .padding(.vertical, 30).padding(.horizontal, 20)
                    }
                }
            }
            .padding(.horizontal, 70).padding(.top, 50)
        }
        .task { await load() }
    }

    private var subtitle: String {
        if isLoading { return "No account needed." }
        if videos.isEmpty { return "Douyin shows a guest only part of a creator's page." }
        return "\(videos.count) recent videos. Douyin shows a guest only part of a creator's page."
    }

    private func card(_ video: CreatorVideo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Color.black.opacity(0.45)
                AsyncImage(url: video.coverURL) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "play.rectangle").font(.system(size: 54, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .frame(width: 300, height: 400).clipped()
                if opening == video.id {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.55))
                } else if let duration = video.duration {
                    Text(Self.length(duration)).font(.system(size: 19, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8)).padding(12)
                }
            }
            .frame(width: 300, height: 400)
            Text(video.title).font(.system(size: 21)).lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(width: 300, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(video.title)
    }

    private func load() async {
        isLoading = true
        problem = nil
        do {
            videos = try await feed.creatorVideos(creator)
            if videos.isEmpty { problem = "Douyin did not show this creator's videos to a guest." }
        } catch {
            problem = error.localizedDescription
        }
        isLoading = false
        focusedVideo = videos.first?.id  // Start on the videos, not on the Follow button above them.
        if UserDefaults.standard.string(forKey: "startCreator") == "play", let first = videos.first { await open(first) }
    }

    private func open(_ video: CreatorVideo) async {
        opening = video.id
        problem = nil
        if await feed.play(video, from: videos, creator: creator) {
            close()
        } else {
            problem = feed.message ?? "This video could not be opened."
        }
        opening = nil
    }

    private static func length(_ seconds: Int) -> String {
        seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
