import AppKit
import Combine
import SwiftUI

/// The window that holds Douyin's guest page. It stays closed in normal use. It opens by itself
/// only when Douyin asks for a verification check, which a person has to complete, and closes
/// again once the visit is let through.
@MainActor
final class PageWindow: NSObject {
    private let window: NSWindow
    private var watching: AnyCancellable?
    private var watchingCreators: AnyCancellable?
    private var openedForCheck = false
    private var feedCheck = false
    private var creatorCheck = false

    init(model: CompanionModel) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Douyin TV Companion"
        window.isReleasedWhenClosed = false  // Closing hides the page; the app keeps serving the TV.
        window.minSize = NSSize(width: 900, height: 620)

        let header = NSHostingView(rootView: PageHeader(model: model, session: model.session))
        let rule = NSBox()
        rule.boxType = .separator
        let page = model.session.webView
        // The creator pages sit behind the feed page and come forward only for a verification check.
        let creatorPage = model.session.creators.webView
        let commentPage = model.session.commentPages.webView
        let content = NSView()
        for view in [header, rule, commentPage, creatorPage, page] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rule.topAnchor.constraint(equalTo: header.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.topAnchor.constraint(equalTo: rule.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            creatorPage.topAnchor.constraint(equalTo: page.topAnchor),
            creatorPage.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            creatorPage.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            creatorPage.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            commentPage.topAnchor.constraint(equalTo: page.topAnchor),
            commentPage.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            commentPage.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            commentPage.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        window.contentView = content
        window.layoutIfNeeded()
        window.center()
        window.setFrameAutosaveName("DouyinPage")

        watching = model.session.$state.removeDuplicates().sink { [weak self] state in
            MainActor.assumeIsolated { self?.follow(state) }
        }
        watchingCreators = model.session.creators.$needsVerification.removeDuplicates().sink { [weak self] needed in
            MainActor.assumeIsolated {
                guard let self else { return }
                content.addSubview(creatorPage, positioned: needed ? .above : .below, relativeTo: page)
                self.creatorCheck = needed
                self.followChecks()
            }
        }
    }

    func show() {
        window.orderFrontRegardless()
        window.makeKey()
        NSApp.activate()
    }

    private func follow(_ state: WebGuestSession.State) {
        if state == .needsVerification {
            feedCheck = true
        } else if state == .ready {
            feedCheck = false
        }
        followChecks()
    }

    /// Opens the window while either page shows a check, and closes it afterwards only if a
    /// check is what opened it.
    private func followChecks() {
        if feedCheck || creatorCheck {
            if !window.isVisible {
                openedForCheck = true
                show()
            }
        } else if openedForCheck {
            openedForCheck = false
            window.orderOut(nil)
        }
    }
}
