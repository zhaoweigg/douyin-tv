import DouyinFeed
import SwiftUI

/// The creators followed on this Apple TV. Following is a local list: the app uses no Douyin
/// account, so Douyin is never told and nothing follows the viewer to another device.
@MainActor
final class FollowStore: ObservableObject {
    @Published private(set) var list: FollowList
    private let defaults: UserDefaults
    private static let key = "followedCreators"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        list = FollowList(stored: defaults.string(forKey: Self.key) ?? "")
    }

    func isFollowing(_ id: String?) -> Bool { id.map(list.contains) ?? false }

    func toggle(id: String, name: String) {
        list.toggle(id: id, name: name)
        defaults.set(list.stored, forKey: Self.key)
    }
}

/// Follow or unfollow one creator.
struct FollowButton: View {
    @ObservedObject var follows: FollowStore
    let id: String
    let name: String

    var body: some View {
        let following = follows.isFollowing(id)
        Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
            follows.toggle(id: id, name: name)
        }
        .accessibilityHint(following ? "Removes this creator from Following on this Apple TV."
                                     : "Adds this creator to Following on this Apple TV.")
    }
}

struct FollowingView: View {
    @ObservedObject var follows: FollowStore
    @ObservedObject var feed: FeedModel
    let close: () -> Void
    @State private var opened: FeedModel.Creator?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 36), count: 3)

    var body: some View {
        ZStack {
            Color(red: 0.075, green: 0.114, blue: 0.173).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                Text("Following").font(.system(size: 52, weight: .bold, design: .rounded))
                Text("Kept on this Apple TV only. No account is used, and Douyin is not told who you follow.")
                    .font(.system(size: 24)).foregroundStyle(Color(red: 0.667, green: 0.725, blue: 0.792))
                if follows.list.creators.isEmpty {
                    Spacer()
                    Text("Choose Follow under a video or on a creator's page, and the creator appears here.")
                        .font(.system(size: 26)).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 36) {
                            ForEach(follows.list.creators) { creator in
                                Button { opened = FeedModel.Creator(id: creator.id, name: creator.name) } label: {
                                    HStack(spacing: 18) {
                                        Image(systemName: "person.crop.circle.fill").font(.system(size: 40))
                                        Text(creator.name).font(.system(size: 26, weight: .medium)).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 10)
                                }
                                .contextMenu {
                                    Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
                                        follows.toggle(id: creator.id, name: creator.name)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 30).padding(.horizontal, 20)
                    }
                    Text("Open a creator to see their videos. Press and hold a name to unfollow.")
                        .font(.system(size: 20)).foregroundStyle(Color(red: 0.667, green: 0.725, blue: 0.792))
                        .padding(.bottom, 30)
                }
            }
            .padding(.horizontal, 70).padding(.top, 50)
        }
        .fullScreenCover(item: $opened) { creator in
            // Choosing a video closes both screens; Menu on the creator's page comes back to this list.
            CreatorView(creator: creator, feed: feed, follows: follows) {
                opened = nil
                close()
            }
        }
    }
}
