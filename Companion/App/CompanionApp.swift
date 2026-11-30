import AppKit
import SwiftUI

/// The companion runs as a background app: an icon in the menu bar, no Dock icon, and no window
/// unless Douyin asks for a verification check or you choose to look at the page.
@main
struct CompanionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            CompanionMenu(model: delegate.model, session: delegate.model.session) { delegate.page.show() }
        } label: {
            MenuBarIcon(model: delegate.model, session: delegate.model.session)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = CompanionModel()
    private(set) lazy var page = PageWindow(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy would compete for the same port and guest session.
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if copies.contains(where: { $0 != .current }) {
            NSApp.terminate(nil)
            return
        }
        _ = page  // The page loads in its window even while the window stays closed.
        Task { await model.start() }
        // The first launch shows the window once, so the address and pairing code are easy to find.
        if !UserDefaults.standard.bool(forKey: "introduced") {
            UserDefaults.standard.set(true, forKey: "introduced")
            page.show()
        }
    }
}

/// What the companion is doing, in words for the menu and the window.
@MainActor
struct CompanionStatus {
    let title: String
    let detail: String
    let symbol: String
    let needsAttention: Bool

    init(model: CompanionModel, session: WebGuestSession) {
        if case .failed(let message) = model.serving {
            self.init("Not serving your Apple TV", message, "exclamationmark.triangle.fill", true)
            return
        }
        switch session.state {
        case .needsVerification:
            self.init("Douyin needs a verification check",
                      "Complete the check in the Douyin page. Videos reach your Apple TV once Douyin lets the visit through.",
                      "hand.raised.fill", true)
        case .failed(let message):
            self.init("Douyin is not loading", message, "wifi.exclamationmark", true)
        case .loading:
            self.init("Opening Douyin as a guest", "No account is used.", "hourglass", false)
        case .ready:
            let found = session.foundCount == 0 ? "Waiting for recommendations."
                : "\(session.foundCount) guest recommendations found."
            self.init("Ready for your Apple TV", "\(found) The app keeps running in the menu bar. No account is used.",
                      "checkmark.circle.fill", false)
        }
    }

    private init(_ title: String, _ detail: String, _ symbol: String, _ needsAttention: Bool) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.needsAttention = needsAttention
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var model: CompanionModel
    @ObservedObject var session: WebGuestSession

    var body: some View {
        let status = CompanionStatus(model: model, session: session)
        Image(systemName: status.needsAttention ? "exclamationmark.triangle.fill" : "play.tv")
            .accessibilityLabel("Douyin TV Companion: \(status.title)")
    }
}

private struct CompanionMenu: View {
    @ObservedObject var model: CompanionModel
    @ObservedObject var session: WebGuestSession
    let showPage: () -> Void

    var body: some View {
        Text(CompanionStatus(model: model, session: session).title)
        if !model.address.isEmpty {
            Text("Address: \(model.address)")
            Text("Pairing code: \(model.code)")
        }
        Divider()
        Button("Show Douyin Page") { showPage() }
        Button("Reload Douyin") { session.start() }
        Divider()
        Toggle("Start at Login", isOn: Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) }))
        if let problem = model.loginItemProblem { Text(problem) }
        Divider()
        Button("Quit Douyin TV Companion") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// The strip above the Douyin page: status, what to enter on the Apple TV, and session actions.
struct PageHeader: View {
    @ObservedObject var model: CompanionModel
    @ObservedObject var session: WebGuestSession
    @State private var confirmingReset = false

    var body: some View {
        let status = CompanionStatus(model: model, session: session)
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                Label(status.title, systemImage: status.symbol)
                    .font(.headline).foregroundStyle(status.needsAttention ? Color.orange : .primary)
                Text(status.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let lastRequest = model.lastRequest {
                    Text("Last request: \(lastRequest)").font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .leading, spacing: 6) {
                Text("Enter on Apple TV").font(.caption).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("Address").foregroundStyle(.secondary)
                        Text(model.address.isEmpty ? "Starting…" : model.address)
                            .font(.body.monospaced()).textSelection(.enabled)
                    }
                    GridRow {
                        Text("Pairing code").foregroundStyle(.secondary)
                        Text(model.code).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
                    }
                }
            }
            Menu {
                Button("Reload Douyin") { session.start() }
                Button("New pairing code") { model.replaceCode() }
                Divider()
                Button("Reset guest session…") { confirmingReset = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Companion actions")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .confirmationDialog("Reset the guest session?", isPresented: $confirmingReset) {
            Button("Reset", role: .destructive) { Task { await session.reset() } }
        } message: {
            Text("This clears Douyin's site data in this app and starts a fresh anonymous visit. Your browsers are not affected.")
        }
    }
}
