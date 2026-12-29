import SwiftUI
import UIKit

/// App-wide toast for surfaced errors (CLAUDE.md §6). Auto-dismisses after 3s; tap to dismiss.
private struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Color.black.opacity(0.85), in: Capsule())
                    .padding(.horizontal, 24)
                    .padding(.bottom, 90)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { withAnimation { self.message = nil } }
                    .task(id: message) {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        withAnimation { self.message = nil }
                    }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message))
    }
}

// MARK: - Overlay window (toast + match banner above sheets)

/// A window whose empty areas pass touches through to the app window below, so
/// app-wide overlays (toast, match banner) can sit ABOVE presented sheets/covers —
/// a SwiftUI `.overlay` on the root view is hidden underneath any sheet.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        // The hosting view itself = transparent background → let the touch through.
        return hit === rootViewController?.view ? nil : hit
    }
}

@MainActor
enum OverlayWindowHost {
    private static var window: UIWindow?
    private static var pendingHide: Task<Void, Never>?

    /// Install `content` in a transparent window above the app's window (once).
    static func install<Content: View>(_ content: Content) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        else { return }

        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear

        let overlay = PassthroughWindow(windowScene: scene)
        overlay.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        overlay.backgroundColor = .clear
        overlay.rootViewController = host
        overlay.isHidden = true    // shown only while there's something to show (setActive)
        window = overlay
    }

    /// Show the overlay window only while a toast/banner is up, so it can never
    /// swallow touches otherwise. Never made key (the keyboard stays in the app window).
    /// Hiding is delayed slightly to let the dismiss animation finish.
    static func setActive(_ active: Bool) {
        pendingHide?.cancel()
        pendingHide = nil
        if active {
            window?.isHidden = false
        } else {
            pendingHide = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                window?.isHidden = true
            }
        }
    }

    /// Dismiss whatever is presented (sheets, covers, alerts) in the app window, then
    /// run `completion`. Used when the match banner's "Say hi" must open a chat even
    /// though another sheet is up.
    static func dismissPresentedInAppWindow(completion: @escaping @MainActor () -> Void) {
        let appWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { !($0 is PassthroughWindow) && $0.rootViewController != nil && !$0.isHidden }
        guard let root = appWindow?.rootViewController, root.presentedViewController != nil else {
            completion()
            return
        }
        root.dismiss(animated: true) {
            Task { @MainActor in completion() }
        }
    }
}
