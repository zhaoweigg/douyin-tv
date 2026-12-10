import DouyinFeed
import SwiftUI

struct CommentsPanel: View {
    let load: (String?, Int) async throws -> CommentPage
    let close: () -> Void

    private enum Focus: Hashable {
        case back, more, close, parent, comment(String), reply(String)
    }

    private struct ListState {
        var comments: [VideoComment] = []
        var cursor: Int? = 0
        var error: String?
        var loaded = false

        mutating func append(_ page: CommentPage) -> VideoComment? {
            var ids = Set(comments.map(\.id))
            let added = page.comments.filter { ids.insert($0.id).inserted }
            comments += added
            cursor = page.nextCursor
            loaded = true
            return added.first
        }
    }

    private struct Request: Equatable {
        var parentID: String?
        var cursor: Int
    }

    @State private var comments = ListState()
    @State private var replies = ListState()
    @State private var parent: VideoComment?
    @State private var detail: VideoComment?
    @State private var returnFromDetail: Focus?
    @State private var request: Request? = Request(parentID: nil, cursor: 0)
    @FocusState private var focus: Focus?

    private var list: ListState { parent == nil ? comments : replies }
    private static let authorColor = Color(red: 0.76, green: 0.97, blue: 0.94)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let detail {
                ScrollView {
                    Text(detail.text)
                        .font(.system(size: 30)).lineSpacing(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
            } else {
                if let parent {
                    panelButton(.parent, action: { showDetail(parent, from: .parent) }) {
                        commentBody(parent, lineLimit: 4).padding(10)
                    }
                    .accessibilityLabel("Read full comment by \(parent.author)")
                    Rectangle().fill(.white.opacity(0.24)).frame(height: 1)
                }
                if let parent {
                    rows(replies, inThread: true).id(parent.id)
                } else {
                    rows(comments, inThread: false)
                }
                if let error = list.error, request == nil {
                    Text(error).font(.system(size: 22)).padding(.horizontal, 10)
                } else if request != nil, !list.comments.isEmpty {
                    ProgressView("Loading more…").padding(.horizontal, 10)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.90), radius: 2, y: 1)
        .background(.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.19)) }
        .focusSection()
        .defaultFocus($focus, .close)
        .onAppear { focus = .close }
        .onExitCommand(perform: goBack)
        .task(id: request) {
            guard let request else { return }
            await fetch(request)
        }
    }

    private var header: some View {
        HStack(spacing: 26) {
            if detail != nil || parent != nil {
                headerButton("Back", icon: "chevron.left", focus: .back, action: goBack)
                    .padding(.leading, 18)
            }
            Text(detail?.author ?? parent.map { "\($0.replyCount) \($0.replyCount == 1 ? "reply" : "replies")" } ?? "Comments")
                .font(.system(size: 25, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if detail == nil, list.cursor != nil, list.loaded || list.error != nil {
                headerButton(list.error != nil ? "Retry" : parent == nil ? "More" : "More replies",
                             icon: nil, focus: .more, action: more)
            }
            headerButton("Close comments", icon: "xmark", focus: .close, action: close)
                .padding(.trailing, 18)
        }
        .padding(.horizontal, 2)
    }

    private func rows(_ state: ListState, inThread: Bool) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: inThread ? 10 : 2) {
                    ForEach(state.comments) { comment in
                        let item: Focus = inThread ? .reply(comment.id) : .comment(comment.id)
                        panelButton(item, action: { select(comment, focus: item, inThread: inThread) }) {
                            if inThread {
                                commentBody(comment, lineLimit: 4).padding(10)
                            } else {
                                commentRow(comment)
                            }
                        }
                        .id(item)
                        .accessibilityLabel("\(comment.author), \(comment.text)")
                        .accessibilityValue(comment.replyCount > 0 && !inThread ? "\(comment.replyCount) replies" : "")
                        .accessibilityIdentifier(inThread ? "reply-\(comment.id)" : "comment-\(comment.id)")
                    }
                    if state.comments.isEmpty {
                        if request != nil {
                            ProgressView(inThread ? "Loading replies…" : "Loading comments…").padding(12)
                        } else if state.error == nil {
                            Text(inThread ? "No replies available." : "No comments yet.")
                                .font(.system(size: 22)).padding(10)
                        }
                    }
                }
            }
            .onChange(of: focus) { _, newFocus in
                switch newFocus {
                case .comment where !inThread, .reply where inThread:
                    if let newFocus { reader.scrollTo(newFocus) }
                default: break
                }
            }
            .onAppear {
                switch focus {
                case .comment where !inThread, .reply where inThread:
                    if let focus { reader.scrollTo(focus, anchor: .center) }
                default: break
                }
            }
        }
    }

    private func commentRow(_ comment: VideoComment) -> some View {
        let name = comment.author.count > 18 ? String(comment.author.prefix(17)) + "…" : comment.author
        let author = Text(name).fontWeight(.semibold).foregroundColor(Self.authorColor)
        let body = comment.text.replacingOccurrences(of: "\n", with: " ")
        return HStack(spacing: 8) {
            Text("\(author)   \(body)")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if comment.replyCount > 0 {
                Text("\(comment.replyCount) \(comment.replyCount == 1 ? "reply" : "replies")")
                    .font(.system(size: 18, weight: .medium)).fixedSize()
            }
        }
        .font(.system(size: 21))
        .padding(.horizontal, 9)
        .frame(height: 33)
    }

    private func commentBody(_ comment: VideoComment, lineLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(comment.author).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Self.authorColor)
            Text(comment.text).font(.system(size: 24)).lineLimit(lineLimit)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panelButton<Label: View>(_ item: Focus, action: @escaping () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .background(focus == item ? .black.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if focus == item { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.82), lineWidth: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CommentButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: item)
    }

    private func headerButton(_ title: String, icon: String?, focus item: Focus,
                              action: @escaping () -> Void) -> some View {
        panelButton(item, action: action) {
            Group {
                if let icon, item == .close || item == .back {
                    Image(systemName: icon)
                } else {
                    Text(title)
                }
            }
            .font(.system(size: 20, weight: .semibold))
            .padding(.horizontal, 11).frame(height: 40)
        }
        .accessibilityLabel(title)
    }

    private func select(_ comment: VideoComment, focus item: Focus, inThread: Bool) {
        if !inThread, comment.replyCount > 0 {
            parent = comment
            replies = ListState()
            request = Request(parentID: comment.id, cursor: 0)
            focus = .back
        } else {
            showDetail(comment, from: item)
        }
    }

    private func showDetail(_ comment: VideoComment, from item: Focus) {
        detail = comment
        returnFromDetail = item
        focus = .back
    }

    private func more() {
        guard request == nil, let cursor = list.cursor else { return }
        request = Request(parentID: parent?.id, cursor: cursor)
    }

    private func goBack() {
        if detail != nil {
            detail = nil
            focus = returnFromDetail
        } else if let parent {
            request = nil
            self.parent = nil
            focus = .comment(parent.id)
        } else {
            close()
        }
    }

    private func fetch(_ work: Request) async {
        do {
            let page = try await load(work.parentID, work.cursor)
            guard !Task.isCancelled, request == work else { return }
            let firstAdded: Focus?
            if work.parentID == nil {
                comments.error = nil
                firstAdded = comments.append(page).map { .comment($0.id) }
            } else {
                replies.error = nil
                firstAdded = replies.append(page).map { .reply($0.id) }
            }
            if focus == .more {
                if let firstAdded { focus = firstAdded }
                else if page.nextCursor == nil { focus = parent == nil ? .close : .back }
            }
        } catch {
            guard !Task.isCancelled, request == work else { return }
            if work.parentID == nil { comments.error = error.localizedDescription }
            else { replies.error = error.localizedDescription }
        }
        request = nil
    }
}

/// Keeps the focus outline inside a row so it doesn't cover the neighboring comments.
private struct CommentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1)
    }
}
