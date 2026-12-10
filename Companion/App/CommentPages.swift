import AppKit
import CompanionCore
import DouyinFeed
import WebKit

/// A separate public video page. Paging uses the page's own scroll and expand controls,
/// and the companion reads the responses the page receives.
@MainActor
final class CommentPages: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private struct Request: Hashable {
        let parentID: String?
        let cursor: Int
    }

    private static let handler = "douyinTVComments"
    let webView: WKWebView
    private var videoID: String?
    private var visit = UUID()
    private var pages: [Request: CommentPage] = [:]
    private var turn: Task<Void, Never>?
    private static let initialUnavailable = "Douyin did not show comments for this video to a guest. Try again or choose another video."
    private static let commentsUnavailable = "Douyin did not show more comments to this guest. Try again or choose another video."
    private static let repliesUnavailable = "Douyin did not show these replies to this guest."

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.applicationNameForUserAgent =
            "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"
        configuration.userContentController.addUserScript(
            WKUserScript(source: WebGuestSession.responseObserver(handler: Self.handler, comments: true),
                         injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1180, height: 780), configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: Self.handler)
        webView.navigationDelegate = self
        // Keep the page quiet even when the user plays the same video on the Apple TV.
        webView.setAllMediaPlaybackSuspended(true)
    }

    func reset() {
        visit = UUID()
        videoID = nil
        pages.removeAll()
        webView.loadHTMLString("", baseURL: nil)
    }

    func load(videoID: String, parentID: String?, cursor: Int) async throws -> CommentPage {
        let previous = turn
        let task = Task { @MainActor in
            await previous?.value
            return try await self.loadInTurn(videoID: videoID, parentID: parentID, cursor: cursor)
        }
        turn = Task { _ = try? await task.value }
        return try await task.value
    }

    private func loadInTurn(videoID: String, parentID: String?, cursor: Int) async throws -> CommentPage {
        guard VideoComment.isIdentifier(videoID) else { throw GuestUnavailable(Self.initialUnavailable) }
        if self.videoID != videoID || webView.url == nil {
            reset()
            self.videoID = videoID
            webView.load(URLRequest(url: URL(string: "https://www.douyin.com/video/\(videoID)")!))
        }

        let visit = self.visit
        if let parentID {
            let request = Request(parentID: parentID, cursor: cursor)
            if let page = pages[request] { return page }
            let parent = pages.filter { $0.key.parentID == nil }.values.lazy
                .flatMap(\.comments).first { $0.id == parentID }
            guard let parent, parent.replyCount > 0 else { throw GuestUnavailable(Self.repliesUnavailable) }
            return try await waitForPage(request, visit: visit, timeout: .seconds(8), parent: parent)
        }

        var next: Int? = cursor
        var comments: [VideoComment] = []
        var seen = Set<String>()
        // The page commonly requests five at a time. Gather enough to fill the first TV pane
        // while returning what arrived if the site stops offering additional guest pages.
        for _ in 0..<4 {
            guard let current = next else { break }
            do {
                let page = try await waitForPage(Request(parentID: nil, cursor: current), visit: visit,
                                                 timeout: .seconds(current == 0 ? 22 : 4))
                comments.append(contentsOf: page.comments.filter { seen.insert($0.id).inserted })
                next = page.nextCursor
                if comments.count >= 20 { break }
            } catch let error as GuestUnavailable {
                if comments.isEmpty {
                    // A retry of the first page starts a fresh visit after a browser failure.
                    if cursor == 0, visit == self.visit { reset() }
                    throw error
                }
                break
            }
        }
        return CommentPage(comments: comments, nextCursor: next)
    }

    private func waitForPage(_ request: Request, visit: UUID, timeout: Duration,
                             parent: VideoComment? = nil) async throws -> CommentPage {
        let deadline = ContinuousClock.now + timeout
        var expanded = false
        while self.visit == visit {
            if let page = pages[request] { return page }
            if ContinuousClock.now >= deadline { break }
            if let videoID, let url = webView.url, url.host == "www.douyin.com", url.path == "/video/\(videoID)" {
                if let parent {
                    if !expanded { expanded = try await expand(parent) }
                } else {
                    await scrollComments(initial: request.cursor == 0)
                }
            }
            try await Task.sleep(for: .milliseconds(450))
        }
        if parent != nil { throw GuestUnavailable(Self.repliesUnavailable) }
        throw GuestUnavailable(request.cursor == 0 ? Self.initialUnavailable : Self.commentsUnavailable)
    }

    private func scrollComments(initial: Bool) async {
        let script = """
        (() => {
          const list = document.querySelector('[data-e2e="comment-list"]');
          if (list) {
            list.lastElementChild?.scrollIntoView({block: 'end', behavior: 'instant'});
          } else if (\(initial)) {
            const icon = document.querySelector('[data-e2e="feed-comment-icon"]');
            if (visibleControl(icon)) icon.click();
          }
        })()
        """
        _ = try? await webView.evaluateJavaScript(Self.visibleControl + script)
    }

    private func expand(_ parent: VideoComment) async throws -> Bool {
        let parentData = try JSONEncoder().encode(parent)
        let script = """
        (() => {
          const parent = \(String(decoding: parentData, as: UTF8.self));
          const list = document.querySelector('[data-e2e="comment-list"]');
          const compact = value => value.replace(/\\s/g, '');
          const row = Array.from(list?.querySelectorAll('[data-e2e="comment-item"]') || []).find(item => {
            const text = compact(item.innerText || '');
            const prefix = compact(parent.text).slice(0, 36);
            return text.startsWith(compact(parent.author)) && text.includes(prefix);
          });
          const button = row?.querySelector('button.comment-reply-expand-btn');
          if (!button) return 'waiting';
          button.scrollIntoView({block: 'center', behavior: 'instant'});
          if (!visibleControl(button)) {
            const login = document.getElementById('douyin_login_comp_scan_code_container');
            return login?.getBoundingClientRect().width > 0 ? 'sign-in' : 'waiting';
          }
          button.click();
          return 'expanded';
        })()
        """
        let result = try? await webView.evaluateJavaScript(Self.visibleControl + script) as? String
        if result == "sign-in" {
            throw GuestUnavailable("Douyin requires signing in to see these replies.")
        }
        return result == "expanded"
    }

    private static let visibleControl = """
    function visibleControl(element) {
      if (!element) return false;
      const rect = element.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return false;
      return element.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2));
    }
    """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let videoID, message.frameInfo.isMainFrame, let page = message.frameInfo.request.url,
              page.host == "www.douyin.com", page.path == "/video/\(videoID)",
              let body = message.body as? [String: String], let address = body["address"], let text = body["text"],
              let url = URLComponents(string: address), url.host == "www.douyin.com" else { return }
        let items = url.queryItems ?? []
        func query(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let cursor = Int(query("cursor") ?? "0"), cursor >= 0 else { return }
        let parentID: String?
        switch url.path {
        case "/aweme/v1/web/comment/list/":
            guard query("aweme_id") == videoID else { return }
            parentID = nil
        case "/aweme/v1/web/comment/list/reply/":
            guard let parent = query("comment_id"), VideoComment.isIdentifier(parent),
                  (query("item_id") ?? query("aweme_id")) == videoID else { return }
            parentID = parent
        default:
            return
        }
        if let result = GuestCommentParser.page(jsonText: text, cursor: cursor) {
            pages[Request(parentID: parentID, cursor: cursor)] = result
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        WebGuestSession.isWebAddress(navigationAction.request.url) ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reset() }
}
