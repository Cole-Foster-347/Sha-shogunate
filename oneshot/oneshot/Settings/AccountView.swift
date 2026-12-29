import SwiftUI
import Supabase

/// Profile tab: your name (shown to your duo partners), email, notifications,
/// sign out, delete account. Duo editing lives in the Duos tab.
struct AccountView: View {
    @EnvironmentObject var appState: AppState
    @State private var name = ""
    @State private var savedFlash = false
    @State private var notificationsOn = false
    @State private var showDelete = false

    private var email: String? { ServiceContainer.shared.authService.currentSession?.user.email }

    var body: some View {
        NavigationStack {
            Form {
                Section(Copy.Account.nameSection) {
                    HStack {
                        TextField(Copy.Account.namePlaceholder, text: $name)
                            .textContentType(.givenName)
                        Button(savedFlash ? Copy.Account.saved : Copy.Account.save) {
                            Task {
                                if await appState.updateName(name) {
                                    savedFlash = true
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    savedFlash = false
                                }
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                                  || name == appState.myName)
                    }
                }

                if let email {
                    Section(Copy.Account.emailSection) {
                        Text(email).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle(Copy.Account.notifications, isOn: $notificationsOn)
                        .onChange(of: notificationsOn) { on in
                            guard on else { return }
                            Task {
                                // Stub returns false until APNs is wired (PushService.swift).
                                notificationsOn = await PushServiceProvider.shared.requestAuthorization()
                            }
                        }
                } footer: {
                    Text(Copy.Account.notificationsFooter)
                }

                Section {
                    Button(Copy.Account.signOut) { Task { await appState.signOut() } }
                    Button(Copy.Account.deleteAccount, role: .destructive) { showDelete = true }
                }
            }
            .navigationTitle(Copy.Account.title)
            .task {
                name = appState.myName ?? ""
                notificationsOn = await PushServiceProvider.shared.isAuthorized
            }
            .alert(Copy.Account.deleteAccount, isPresented: $showDelete) {
                Button(Copy.Duos.cancel, role: .cancel) {}
                Button(Copy.Account.deleteAccount, role: .destructive) {
                    Task { await appState.deleteAccount() }
                }
            } message: {
                Text(Copy.Account.deleteConfirm)
            }
        }
    }
}
