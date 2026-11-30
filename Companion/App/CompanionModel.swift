import CompanionCore
import Foundation
import ServiceManagement
import SystemConfiguration

/// Owns the guest session and the local bridge the Apple TV connects to.
@MainActor
final class CompanionModel: ObservableObject {
    enum Serving: Equatable {
        case starting, running, failed(String)
    }

    /// The first port tried. If another app holds it, the next free one is used and remembered.
    static let preferredPort: UInt16 = 8787

    @Published private(set) var serving: Serving = .starting
    @Published private(set) var code: String
    @Published private(set) var address = ""
    @Published private(set) var lastRequest: String?
    @Published private(set) var startsAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var loginItemProblem: String?
    let session = WebGuestSession()

    private var listener: HTTPListener?
    private var server: BridgeServer?
    private var started = false
    private var activity: NSObjectProtocol?

    init() {
        // The code survives relaunches so the TV stays paired. It is not a Douyin credential.
        let saved = UserDefaults.standard.string(forKey: "pairingCode")
        let code = saved?.count == 8 ? saved! : Self.newCode()
        UserDefaults.standard.set(code, forKey: "pairingCode")
        self.code = code
    }

    func start() async {
        guard !started else { return }
        started = true
        // With no window on screen macOS would otherwise slow the app down and delay the TV's requests.
        // The Mac may still go to sleep when idle.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Serving videos to Apple TV")
        session.start()
        // The TV app accepts plain HTTP only for Bonjour (.local) names.
        let name = SCDynamicStoreCopyLocalHostName(nil) as String? ?? "localhost"
        let saved = UInt16(exactly: UserDefaults.standard.integer(forKey: "port")) ?? 0
        let candidates = (saved > 0 ? [saved] : []) + (0..<10).map { Self.preferredPort + $0 }
        for port in candidates {
            let address = "http://\(name).local:\(port)"
            let server = BridgeServer(publicURL: address, code: code, guest: session) { [weak self] line in
                Task { @MainActor in self?.lastRequest = line }
            }
            guard let listener = try? HTTPListener(port: port, loopbackOnly: false, handler: { await server.handle($0, $1) }),
                  (try? await listener.start()) != nil else { continue }
            UserDefaults.standard.set(Int(port), forKey: "port")
            self.listener = listener
            self.server = server
            self.address = address
            serving = .running
            return
        }
        serving = .failed("No free port was found near \(Self.preferredPort) on this Mac. Quit other local servers, then quit and reopen Douyin TV Companion.")
    }

    /// Adds or removes the app from the Mac's login items, so it is running whenever you are signed in.
    func setStartsAtLogin(_ wanted: Bool) {
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemProblem = nil
        } catch {
            loginItemProblem = "Start at Login could not be changed. Move the app to the Applications folder and try again."
        }
        if SMAppService.mainApp.status == .requiresApproval {
            loginItemProblem = "Allow Douyin TV Companion in System Settings > General > Login Items."
        }
        startsAtLogin = SMAppService.mainApp.status == .enabled
    }

    func replaceCode() {
        code = Self.newCode()
        UserDefaults.standard.set(code, forKey: "pairingCode")
        server?.code = code
    }

    private static func newCode() -> String {
        String((0..<8).map { _ in "0123456789ABCDEF".randomElement()! })
    }
}
