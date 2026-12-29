import SwiftUI

// Note: Main entry point is in oneshotApp.swift

// MARK: - Root View
struct RootView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var auth = ServiceContainer.shared.authService
    @State private var showSplash = true

    var body: some View {
        ZStack {
            if showSplash {
                SplashView { withAnimation(.easeInOut(duration: 0.4)) { showSplash = false } }
                    .transition(.opacity)
            } else {
                content.transition(.opacity)
            }
        }
        // Toast + match banner live in their own window ABOVE any presented sheet.
        .onAppear {
            OverlayWindowHost.install(AppOverlayView().environmentObject(appState))
        }
        .onChange(of: overlayActive) { OverlayWindowHost.setActive($0) }
        // Any signed-in state with nothing loaded yet (fresh sign-in) → load duos.
        .task(id: auth.isAuthenticated) { await appState.loadUserDataIfNeeded() }
    }

    private var overlayActive: Bool { appState.toast != nil || appState.matchBanner != nil }

    @ViewBuilder private var content: some View {
        Group {
            if appState.isRestoringSession {
                // Still restoring the persisted session — don't guess a screen yet.
                ProgressView().controlSize(.large)
            } else if !auth.isAuthenticated {
                WelcomeView()
            } else {
                switch appState.duoLoadState {
                case .idle, .loading:
                    // Signed in but duos not read yet — never guess "no duo".
                    ProgressView().controlSize(.large)
                case .failed(let message):
                    LoadErrorView(title: Copy.AppShell.duosLoadFailedTitle,
                                  subtitle: Copy.AppShell.duosLoadFailedSubtitle,
                                  detail: message,
                                  isRetrying: appState.isLoading) {
                        Task { await appState.retryLoadUserData() }
                    }
                    .toolbarSignOut(appState)
                case .loaded:
                    if appState.currentDuo == nil {
                        // Loaded successfully and I have no active duo — create or join one.
                        DuoSetupView()
                    } else {
                        MainTabView()
                    }
                }
            }
        }
        .animation(.easeInOut, value: appState.currentDuo?.id)
        .animation(.easeInOut, value: appState.isRestoringSession)
        .animation(.easeInOut, value: appState.duoLoadState)
    }
}

// MARK: - App overlay (separate window; see OverlayWindowHost)
struct AppOverlayView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        Color.clear
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if let banner = appState.matchBanner {
                    MatchBannerView(
                        data: banner,
                        onSayHi: { appState.openChatFromBanner(banner.matchId) },
                        onDismiss: {
                            // Only clear THIS banner, never a newer one that replaced it.
                            guard appState.matchBanner?.matchId == banner.matchId else { return }
                            withAnimation { appState.matchBanner = nil }
                        }
                    )
                    .id(banner.matchId)   // a new match gets a fresh banner (animation + timer)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: appState.matchBanner)
            .toast($appState.toast)
    }
}

// MARK: - Load error (with Retry)
struct LoadErrorView: View {
    let title: String
    let subtitle: String
    var detail: String? = nil
    var isRetrying = false
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 56))
                .foregroundStyle(.uchicagoMaroon.gradient)
            Text(title).font(.title2.bold())
            Text(subtitle)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.tertiary)
            }
            Button(action: onRetry) {
                if isRetrying {
                    ProgressView().tint(.white)
                } else {
                    Text(Copy.AppShell.retry).fontWeight(.semibold)
                }
            }
            .frame(minWidth: 140)
            .padding(.vertical, 10)
            .background(Color.uchicagoMaroon, in: Capsule())
            .foregroundColor(.white)
            .disabled(isRetrying)
        }
        .padding()
    }
}

private extension View {
    /// Sign-out escape hatch for full-screen states outside MainTabView.
    func toolbarSignOut(_ appState: AppState) -> some View {
        NavigationStack {
            self.toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(Copy.Account.signOut) { Task { await appState.signOut() } }
                        .foregroundColor(.uchicagoMaroon)
                }
            }
        }
    }
}

// MARK: - Duo Setup (signed in, no duo yet)
struct DuoSetupView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        NavigationStack {
            DuoSetupFlowView()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(Copy.Account.signOut) { Task { await appState.signOut() } }
                        .foregroundColor(.uchicagoMaroon)
                }
            }
        }
    }
}

#Preview {
    RootView()
        .environmentObject(AppState())
}
