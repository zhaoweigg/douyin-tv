import AppKit
import CompanionCore
import DouyinFeed
import os
import WebKit

/// Douyin's public guest page in a real WebKit view. The page runs untouched; the app only
/// observes the recommendation data it loads, the same way a visitor's browser receives it.
/// No account is used and nothing is read from Safari or any other browser.
@MainActor
final class WebGuestSession: NSObject, ObservableObject, GuestSource {
    enum State: Equatable {
        case loading, ready, needsVerification, failed(String)
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var foundCount = 0

    let webView: WKWebView
    /// Creators' public pages, in a view of their own so browsing one never disturbs the feed.
    let creators = CreatorPages()
    let commentPages = CommentPages()
    private var shareVideos = Set<String>()
    private var pending: [String] = []
    private var videos: [String: GuestVideo] = [:]
    private var order: [String] = []
    private var delivered = Set<String>()
    /// When the page last supplied each video's address; addresses expire after a few hours.
    private var seenAt: [String: Date] = [:]
    private var userAgent = ""
    private var monitor: Task<Void, Never>?
    private var topUp: Task<Void, Never>?
    // The current visit to the guest page: whether it has produced any recommendations yet,
    // and how long to give it. With the window closed or the display asleep, WebKit runs the
    // page slowly and the first recommendations can take over a minute.
    private var visitDelivered = false
    private var visitDeadline = ContinuousClock.now
    private static let visitPatience = Duration.seconds(150)
    // Page titles and counts only; never addresses, cookies, or the pairing code.
    private let log = Logger(subsystem: "dev.douyintv.companion", category: "guest")

    private static let home = URL(string: "https://www.douyin.com/?recommend=1")!
    private static let verificationMessage =
        "Douyin is asking for a verification check. Complete it in the Douyin TV Companion window that opened on your Mac, then try again."

    override init() {
        let configuration = WKWebViewConfiguration()
        // The app keeps its own website data, separate from every browser on this Mac.
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.applicationNameForUserAgent =
            "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.observer, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: "douyinTVFeed")
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
    }

    /// Opens a fresh anonymous visit. Videos already found stay available to the TV.
    func start() {
        state = .loading
        visit()
        if monitor == nil {
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.inspectPage()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func visit() {
        visitDelivered = false
        visitDeadline = ContinuousClock.now + Self.visitPatience
        webView.load(URLRequest(url: Self.home))
    }

    /// Forgets the guest session: cookies, site data, and every video seen so far.
    func reset() async {
        topUp?.cancel()
        topUp = nil
        commentPages.reset()
        await webView.configuration.websiteDataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        pending = []
        videos = [:]
        order = []
        delivered = []
        seenAt = [:]
        shareVideos = []
        foundCount = 0
        start()
    }

    // MARK: GuestSource

    func fetch() async throws -> [GuestVideo] {
        if webView.url == nil { start() }
        forgetStaleWaiting()
        let deadline = ContinuousClock.now + .seconds(40)
        while pending.isEmpty && ContinuousClock.now < deadline {
            if state == .needsVerification { throw GuestUnavailable(Self.verificationMessage) }
            if case .failed(let message) = state { throw GuestUnavailable(message) }
            loadMoreIfIdle()
            try await Task.sleep(for: .milliseconds(250))
        }
        var results: [GuestVideo] = []
        while !pending.isEmpty && results.count < 6 {
            let identifier = pending.removeFirst()
            if let video = videos[identifier], !delivered.contains(identifier) {
                results.append(video)
                delivered.insert(identifier)
            }
        }
        guard !results.isEmpty else {
            if order.isEmpty && !visitDelivered && ContinuousClock.now < visitDeadline {
                throw GuestUnavailable(
                    "Douyin TV Companion is still opening Douyin on your Mac. Try again in a minute.")
            }
            if topUp != nil {
                throw GuestUnavailable(
                    "Douyin TV Companion is fetching fresh videos on your Mac. Try again in a minute.")
            }
            throw GuestUnavailable(
                "Douyin is not serving guest recommendations right now. Check Douyin TV Companion in the "
                + "menu bar on your Mac, or try again later. This app does not require or support signing in.")
        }
        // Fetch ahead of the viewer so the TV rarely waits.
        if pending.count < 12 { loadMoreIfIdle() }
        return results
    }

    func playback(id: String) async throws -> PlaybackRequest {
        guard let video = videos[id] else {
            throw GuestUnavailable("This video has left the guest session. Load the next video.")
        }
        if shareVideos.contains(id) {
            // A share-page address redirects to a video server, so no cookies travel with it.
            return PlaybackRequest(url: video.mediaURL, headers: [
                "Referer": "https://www.iesdouyin.com/", "User-Agent": CreatorPages.agent])
        }
        var headers = ["Referer": "https://www.douyin.com/"]
        if !userAgent.isEmpty { headers["User-Agent"] = userAgent }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        if let cookie = GuestCookies.header(for: video.mediaURL, from: cookies) { headers["Cookie"] = cookie }
        return PlaybackRequest(url: video.mediaURL, headers: headers)
    }

    func creatorVideos(creatorID: String) async throws -> [CreatorListing] {
        try await creators.videos(creatorID: creatorID)
    }

    func comments(videoID: String, parentID: String?, cursor: Int) async throws -> CommentPage {
        try await commentPages.load(videoID: videoID, parentID: parentID, cursor: cursor)
    }

    func video(id: String) async throws -> GuestVideo {
        let address = try await creators.address(videoID: id)
        let video = GuestVideo(id: id, title: creators.title(for: id) ?? "Douyin video",
                               author: "Douyin creator", mediaURL: address)
        // Known to the relay as well, but not queued for the recommendation feed.
        if videos[id] == nil { order.append(id) }
        videos[id] = video
        shareVideos.insert(id)
        delivered.insert(id)
        return video
    }

    // MARK: More recommendations

    /// Drops videos that waited so long that their addresses have expired or soon will, for
    /// example overnight. Forgotten entirely, so a later visit can offer them again.
    private func forgetStaleWaiting() {
        let stale = pending.filter { !GuestFreshness.isFresh(seen: seenAt[$0] ?? .distantPast) }
        guard !stale.isEmpty else { return }
        for identifier in stale {
            videos[identifier] = nil
            seenAt[identifier] = nil
        }
        let gone = Set(stale)
        pending.removeAll { gone.contains($0) }
        order.removeAll { gone.contains($0) }
        foundCount = order.count
        log.info("Dropped \(stale.count) waiting videos whose addresses were too old.")
    }

    private func loadMoreIfIdle() {
        guard topUp == nil, state == .ready else { return }
        topUp = Task { [weak self] in
            await self?.loadMore()
            self?.topUp = nil
        }
    }

    /// Waits for the current visit if it is still loading, then moves down the feed as a viewer
    /// would, and only if the page offers nothing new starts a fresh visit.
    private func loadMore() async {
        let before = Set(videos.keys)
        func foundNew() -> Bool { videos.keys.contains { !before.contains($0) } }
        /// True once new videos arrived or there is a reason to stop looking.
        func settled(by deadline: ContinuousClock.Instant) async -> Bool {
            while ContinuousClock.now < deadline {
                if foundNew() || Task.isCancelled || state == .needsVerification { return true }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return foundNew()
        }
        // Reloading a page that is still loading only makes it start over.
        if !visitDelivered, await settled(by: visitDeadline) { return }
        if visitDelivered {
            // A visible page asks Douyin for more as the viewer moves on. A page WebKit treats as
            // hidden did not respond to this in testing, so only a few presses are spent on it.
            for _ in 0..<3 {
                pressDownArrow()
                if await settled(by: ContinuousClock.now + .milliseconds(900)) { return }
            }
        }
        log.info("The page offered nothing new. Starting a fresh visit.")
        visit()
        if await settled(by: visitDeadline) { return }
        log.notice("A fresh visit brought no new recommendations.")
    }

    // MARK: Page observation

    private func remember(jsonText: String) {
        let known = order.count
        let found = GuestFeedParser.extract(jsonText: jsonText)
        if !found.isEmpty { visitDelivered = true }
        for video in found {
            if videos[video.id] == nil {
                pending.append(video.id)
                order.append(video.id)
            }
            videos[video.id] = video
            seenAt[video.id] = Date()
        }
        if order.count != known { log.info("Recommendations seen: \(self.order.count), waiting: \(self.pending.count)") }
        // History is bounded; the TV only needs the current and recent videos.
        while order.count > 240 {
            let identifier = order.removeFirst()
            videos[identifier] = nil
            seenAt[identifier] = nil
            shareVideos.remove(identifier)
            delivered.remove(identifier)
            pending.removeAll { $0 == identifier }
        }
        foundCount = order.count
    }

    /// Reads the page's state once: whether Douyin is showing a check, and any data embedded in the page.
    private func inspectPage() async {
        let probe = """
        ({ title: document.title || "",
           host: location.hostname,
           settled: document.readyState !== "loading",
           agent: navigator.userAgent,
           challenge: Array.from(document.querySelectorAll('iframe[src*="verifycenter"], #captcha_container iframe'))
                           .some((frame) => {
                             const box = frame.getBoundingClientRect();
                             return box.width > 50 && box.height > 50 && getComputedStyle(frame).visibility !== 'hidden';
                           }),
           scripts: Array.from(document.querySelectorAll('script[type="application/json"], script#RENDER_DATA'))
                         .filter((node) => !node.__douyinTVRead)
                         .map((node) => { node.__douyinTVRead = true; return node.textContent || ""; }) })
        """
        guard let page = try? await webView.evaluateJavaScript(probe) as? [String: Any],
              (page["host"] as? String ?? "").hasSuffix("douyin.com") else { return }
        if let agent = page["agent"] as? String { userAgent = agent }
        let title = page["title"] as? String ?? ""
        let challenged = page["challenge"] as? Bool == true
        if title.contains("验证") || challenged {
            if state != .needsVerification {
                log.notice("Verification shown. Title: \(title, privacy: .public); visible check frame: \(challenged)")
            }
            state = .needsVerification
            return
        }
        for script in page["scripts"] as? [String] ?? [] {
            remember(jsonText: script.removingPercentEncoding ?? script)
        }
        if page["settled"] as? Bool == true && state != .ready {
            log.notice("Guest page ready. Title: \(title, privacy: .public)")
            state = .ready
        }
    }

    private func pressDownArrow() {
        log.info("Advancing the feed. In a window: \(self.webView.window != nil)")
        guard let window = webView.window else {
            webView.evaluateJavaScript(
                "document.body && document.body.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowDown', code: 'ArrowDown', keyCode: 40, which: 40, bubbles: true}))")
            return
        }
        window.makeFirstResponder(webView)
        let arrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 125) else { continue }
            if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
        }
    }

    /// Runs in the page before its own scripts. It copies feed responses the page already
    /// receives to the app and keeps the page's player silent. It sends and signs nothing itself.
    static let observer = responseObserver(handler: "douyinTVFeed", comments: false)

    static func responseObserver(handler: String, comments: Bool) -> String {
        """
        (() => {
          if (window.__douyinTVObserver) return;
          window.__douyinTVObserver = true;
          const report = (text, url) => {
            try {
              window.webkit.messageHandlers.\(handler).postMessage(\(comments) ?
                { text: String(text), address: new URL(url, location.href).href } : String(text));
            } catch (error) {}
          };
          const wanted = (address) => {
            try {
              const url = new URL(String(address), location.href);
              return (url.hostname === 'www.douyin.com' || url.hostname === 'www.iesdouyin.com')
                  && \(comments ? "url.pathname.startsWith('/aweme/v1/web/comment/list')" : "url.pathname.includes('/aweme/')");
            } catch (error) { return false; }
          };
          const nativeFetch = window.fetch;
          if (nativeFetch) {
            window.fetch = function (...args) {
              const result = nativeFetch.apply(this, args);
              try {
                const address = args[0] && args[0].url ? args[0].url : args[0];
                if (wanted(address)) {
                  result.then((response) => {
                    if (response.status === 200) response.clone().text().then(text => report(text, address)).catch(() => {});
                  }).catch(() => {});
                }
              } catch (error) {}
              return result;
            };
          }
          const open = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (method, address) {
            this.__douyinTVAddress = address;
            return open.apply(this, arguments);
          };
          const send = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.send = function () {
            if (wanted(this.__douyinTVAddress)) {
              this.addEventListener('load', () => {
                try {
                  if (this.status !== 200) return;
                  if (this.responseType === '' || this.responseType === 'text') report(this.responseText, this.__douyinTVAddress);
                  else if (this.responseType === 'json') report(JSON.stringify(this.response), this.__douyinTVAddress);
                } catch (error) {}
              });
            }
            return send.apply(this, arguments);
          };
          // Only the Apple TV should produce sound.
          setInterval(() => document.querySelectorAll('video').forEach((video) => { video.muted = true; }), 1000);
        })();
        """
    }
}

extension WebGuestSession: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
        remember(jsonText: text)
    }
}

extension WebGuestSession: WKNavigationDelegate {
    /// Douyin's pages try to hand off to its app through a custom link. macOS would show a
    /// "no application set to open the URL" dialog for each one, so only web addresses load.
    static func isWebAddress(_ url: URL?) -> Bool {
        ["http", "https", "about", "blob", "data"].contains(url?.scheme?.lowercased() ?? "")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        Self.isWebAddress(navigationAction.request.url) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        state = .failed("Douyin could not be reached from this Mac. Check the internet connection, then choose Reload Douyin in the companion's menu.")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        state = .failed("The Douyin page stopped loading. Choose Reload Douyin in the companion's menu.")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        state = .failed("The Douyin page stopped unexpectedly. Choose Reload Douyin in the companion's menu.")
    }
}
