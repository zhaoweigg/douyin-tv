import AppKit
import CompanionCore
import os
import WebKit

/// Douyin's public share pages: the pages a shared link opens for someone without the app.
/// A creator's share page lists their recent videos, and a video's share page plays it. Both
/// are shown to anonymous visitors. As with the feed, the pages run untouched; the app only
/// observes the list the page requests and the address the page's own player uses.
@MainActor
final class CreatorPages: NSObject, ObservableObject {
    /// True while one of these pages shows a verification check that a person has to complete.
    @Published private(set) var needsVerification = false

    let webView: WKWebView
    private var collecting = false
    private var found: [CreatorListing] = []
    private var lists: [String: (at: ContinuousClock.Instant, videos: [CreatorListing])] = [:]
    private var titles: [String: String] = [:]
    private var addresses: [String: URL] = [:]
    private var turn: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    // Counts and outcomes only; never addresses or identifiers.
    private let log = Logger(subsystem: "dev.douyintv.companion", category: "creator")

    /// The share pages are Douyin's mobile pages, so this view presents itself as mobile Safari.
    static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let verificationMessage =
        "Douyin is asking for a verification check before showing this creator. Complete it in the "
        + "Douyin TV Companion window that opened on your Mac, then try again."

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.addUserScript(
            WKUserScript(source: WebGuestSession.observer, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = Self.agent
        super.init()
        configuration.userContentController.add(self, name: "douyinTVFeed")
        webView.navigationDelegate = self
    }

    /// The videos a creator's share page shows a guest: the most recent ones, not the full history.
    func videos(creatorID: String) async throws -> [CreatorListing] {
        try await inTurn { try await self.loadList(creatorID) }
    }

    /// The address a video's share page plays.
    func address(videoID: String) async throws -> URL {
        try await inTurn { try await self.loadVideo(videoID) }
    }

    func title(for videoID: String) -> String? { titles[videoID] }

    // MARK: Pages

    private func loadList(_ creatorID: String) async throws -> [CreatorListing] {
        if let cached = lists[creatorID], ContinuousClock.now - cached.at < .seconds(600) { return cached.videos }
        guard let page = URL(string: "https://www.iesdouyin.com/share/user/\(creatorID)") else {
            throw GuestUnavailable("This creator cannot be opened.")
        }
        collecting = true
        defer { collecting = false }
        // The page occasionally skips its list request; one reload is what a visitor would do.
        for attempt in 1...2 where found.isEmpty || attempt == 1 {
            found = []
            webView.load(URLRequest(url: page))
            // When the list comes at all it comes within a few seconds, even with the window closed.
            let deadline = ContinuousClock.now + .seconds(attempt == 1 ? 8 : 10)
            while found.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(300))
                try await stopIfCheckShown()
            }
        }
        guard !found.isEmpty else {
            log.notice("A creator page showed no list.")
            throw GuestUnavailable("Douyin did not show this creator's videos to a guest. Try again, or choose another creator.")
        }
        try await Task.sleep(for: .milliseconds(400))  // A second part of the list may be right behind.
        let videos = found
        log.info("A creator page listed \(videos.count) videos.")
        if lists.count > 40 { lists.removeAll() }
        if titles.count > 2000 { titles.removeAll() }
        lists[creatorID] = (ContinuousClock.now, videos)
        for video in videos { titles[video.id] = video.title }
        return videos
    }

    private func loadVideo(_ videoID: String) async throws -> URL {
        if let known = addresses[videoID] { return known }
        guard let page = URL(string: "https://www.iesdouyin.com/share/video/\(videoID)") else {
            throw GuestUnavailable("This video cannot be opened.")
        }
        webView.load(URLRequest(url: page))
        // Reads what the page's own player was given; only once the page is the one asked for.
        let probe = """
        (() => {
          if (!location.pathname.includes('/share/video/\(videoID)')) return '';
          const player = document.querySelector('video');
          if (!player) return '';
          return player.currentSrc || player.src || ((player.querySelector('source') || {}).src) || '';
        })()
        """
        let deadline = ContinuousClock.now + .seconds(25)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(300))
            if let text = try? await webView.evaluateJavaScript(probe) as? String,
               let address = GuestFeedParser.mediaURL(text), address.scheme?.lowercased() == "https" {
                if addresses.count > 400 { addresses.removeAll() }
                addresses[videoID] = address
                webView.loadHTMLString("", baseURL: nil)  // The page has done its part; let it go.
                return address
            }
            try await stopIfCheckShown()
        }
        log.notice("A video page offered no address.")
        throw GuestUnavailable("Douyin did not offer this video to a guest. Try another video.")
    }

    /// One page at a time: the TV may ask for a list and a video close together.
    private func inTurn<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        let previous = turn
        let task = Task { @MainActor () throws -> Value in
            await previous?.value
            return try await work()
        }
        turn = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: Verification

    private func checkShown() async -> Bool {
        let probe = """
        ({ title: document.title || "",
           challenge: Array.from(document.querySelectorAll('iframe[src*="verifycenter"], #captcha_container iframe'))
                           .some((frame) => {
                             const box = frame.getBoundingClientRect();
                             return box.width > 50 && box.height > 50 && getComputedStyle(frame).visibility !== 'hidden';
                           }) })
        """
        guard let page = try? await webView.evaluateJavaScript(probe) as? [String: Any] else { return false }
        return (page["title"] as? String ?? "").contains("验证") || page["challenge"] as? Bool == true
    }

    private func stopIfCheckShown() async throws {
        guard await checkShown() else { return }
        log.notice("A share page showed a verification check.")
        needsVerification = true
        // Leave the page as it is for the person at the Mac, and notice when they are done.
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if await !self.checkShown() {
                    self.needsVerification = false
                    return
                }
            }
        }
        throw GuestUnavailable(Self.verificationMessage)
    }
}

extension CreatorPages: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard collecting, message.frameInfo.isMainFrame, let text = message.body as? String else { return }
        for listing in CreatorListParser.extract(jsonText: text) where !found.contains(where: { $0.id == listing.id }) {
            found.append(listing)
        }
    }
}

extension CreatorPages: WKNavigationDelegate {
    /// The share pages repeatedly try to open the Douyin app through a custom link. Those are
    /// refused here; otherwise macOS shows a dialog on the Mac for every attempt.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if WebGuestSession.isWebAddress(navigationAction.request.url) { return .allow }
        log.info("Refused a link that would open another app.")
        return .cancel
    }
}
