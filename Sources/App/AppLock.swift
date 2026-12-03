import SwiftUI
import LocalAuthentication
import UIKit

/// Mihon's Security settings: Face ID to open the app (after it's been away for a while), and a secure screen that
/// hides the content in the app switcher. Both draw in their own window above everything (the reader is a
/// full-screen cover, which an overlay on the root view wouldn't cover).
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()

    static let requireKey = "requireUnlock"
    static let afterKey = "lockAfterMinutes"
    static let secureKey = "secureScreen"

    private(set) var locked = false
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var lockWindow: UIWindow?
    @ObservationIgnored private var coverWindow: UIWindow?
    @ObservationIgnored private var authenticating = false

    private var requireUnlock: Bool { UserDefaults.standard.bool(forKey: Self.requireKey) }
    private var secure: Bool { UserDefaults.standard.bool(forKey: Self.secureKey) }

    /// At launch.
    func start() {
        if requireUnlock { lock() }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            hideCover()
            if let left = leftAt, requireUnlock {
                let minutes = UserDefaults.standard.integer(forKey: Self.afterKey)
                if Date().timeIntervalSince(left) >= Double(minutes) * 60 { lock() }
            }
            leftAt = nil
            if locked { Task { await unlock() } }
        case .inactive:
            if secure { showCover() }
        case .background:
            if leftAt == nil { leftAt = .now }
            if secure { showCover() }
        @unknown default: break
        }
    }

    private func lock() {
        locked = true
        guard lockWindow == nil, let scene = Self.scene else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 2
        w.rootViewController = UIHostingController(rootView: LockScreen())
        w.makeKeyAndVisible()
        lockWindow = w
    }

    /// Face ID (or the passcode when Face ID fails or isn't set up).
    func unlock() async {
        guard locked, !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            // No passcode on the phone: nothing to check against, don't lock the owner out.
            finishUnlock(); return
        }
        if (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Manako")) == true {
            finishUnlock()
        }
    }

    private func finishUnlock() {
        locked = false
        lockWindow?.isHidden = true
        lockWindow = nil
    }

    private func showCover() {
        guard coverWindow == nil, let scene = Self.scene else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: PrivacyCover())
        w.isHidden = false
        coverWindow = w
    }

    private func hideCover() {
        coverWindow?.isHidden = true
        coverWindow = nil
    }

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}

private struct LockScreen: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Manako is locked").font(.title3.weight(.semibold))
            Button("Unlock") { Task { await AppLock.shared.unlock() } }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

private struct PrivacyCover: View {
    var body: some View {
        Image(systemName: "book.closed.fill").font(.system(size: 48)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
    }
}

/// More › Settings › Security.
struct SecuritySettingsView: View {
    @AppStorage(AppLock.requireKey) private var requireUnlock = false
    @AppStorage(AppLock.afterKey) private var lockAfter = 0
    @AppStorage(AppLock.secureKey) private var secure = false

    var body: some View {
        Form {
            Section {
                Toggle("Require Face ID", isOn: $requireUnlock)
                if requireUnlock {
                    Picker("Lock when away for", selection: $lockAfter) {
                        Text("Always").tag(0)
                        Text("1 minute").tag(1)
                        Text("5 minutes").tag(5)
                        Text("15 minutes").tag(15)
                        Text("1 hour").tag(60)
                    }
                }
            } footer: {
                Text("Asks for Face ID (or your passcode) when you open Manako after it's been in the background this long.")
            }
            Section {
                Toggle("Secure screen", isOn: $secure)
            } footer: {
                Text("Hides what's on screen in the app switcher.")
            }
        }
        .navigationTitle("Security")
    }
}
