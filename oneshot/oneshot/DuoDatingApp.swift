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
        .toast($appState.toast)
    }

    @ViewBuilder private var content: some View {
        Group {
            if appState.isRestoringSession {
                // Still restoring the persisted session — don't guess a screen yet.
                ProgressView().controlSize(.large)
            } else if !auth.isAuthenticated {
                WelcomeView()
            } else if appState.currentDuo == nil {
                // Signed in, no active duo — create or join one
                DuoSetupView()
            } else {
                MainTabView()
            }
        }
        .animation(.easeInOut, value: appState.currentDuo?.id)
        .animation(.easeInOut, value: appState.isRestoringSession)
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
