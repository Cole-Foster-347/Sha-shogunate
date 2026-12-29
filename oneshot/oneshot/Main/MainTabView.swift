import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: Tab = .discover
    @State private var chatMatch: IdentifiedMatch?
    /// True while the APP (not the user) is dismissing presented sheets, so the
    /// weekly-reset sheet closing then isn't recorded as "dismissed for this week".
    @State private var appDrivenDismiss = false

    enum Tab: Int, CaseIterable {
        case discover
        case matches
        case duo
        case thingsToDo
        case profile

        var title: String {
            switch self {
            case .discover: return Copy.Tabs.browse
            case .matches: return Copy.Tabs.matches
            case .duo: return Copy.Tabs.duos
            case .thingsToDo: return Copy.Tabs.thingsToDo
            case .profile: return Copy.Tabs.profile
            }
        }

        var icon: String {
            switch self {
            case .discover: return "rectangle.stack.fill"
            case .matches: return "heart.text.square.fill"
            case .duo: return "person.2.fill"
            case .thingsToDo: return "map.fill"
            case .profile: return "person.crop.circle.fill"
            }
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            // Canonical Browse (reads duo_profile). Replaces the dead-schema DiscoverView.
            BrowseView()
                .tabItem {
                    Label(Tab.discover.title, systemImage: Tab.discover.icon)
                }
                .tag(Tab.discover)

            // Canonical matches + live chat (reads match/chat_message via Realtime).
            MatchListView()
                .tabItem {
                    Label(Tab.matches.title, systemImage: Tab.matches.icon)
                }
                .tag(Tab.matches)

            DuoManagementView()
                .tabItem {
                    Label(Tab.duo.title, systemImage: Tab.duo.icon)
                }
                .tag(Tab.duo)

            ThingsToDoView()
                .tabItem {
                    Label(Tab.thingsToDo.title, systemImage: Tab.thingsToDo.icon)
                }
                .tag(Tab.thingsToDo)

            AccountView()
                .tabItem {
                    Label(Tab.profile.title, systemImage: Tab.profile.icon)
                }
                .tag(Tab.profile)
        }
        .tint(.uchicagoMaroon)
        // The live match banner + toast render in AppOverlayView (own window, above
        // sheets). "Say hi" lands here: close whatever is presented, then open the chat.
        .onChange(of: appState.requestedChatMatchId) { id in
            guard let id else { return }
            appState.requestedChatMatchId = nil
            appDrivenDismiss = true
            OverlayWindowHost.dismissPresentedInAppWindow {
                chatMatch = IdentifiedMatch(id: id)
                appDrivenDismiss = false
            }
        }
        .sheet(item: $chatMatch) { m in
            NavigationStack {
                MatchChatView(matchId: m.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(Copy.AppShell.done) { chatMatch = nil }
                        }
                    }
            }
        }
        // Weekly reset (§9): once per ISO week per duo, until answered or dismissed.
        // Hidden (not dismissed) while a chat sheet is up; only a USER swipe-away counts
        // as "don't ask again this week".
        .sheet(isPresented: Binding(
            get: { appState.needsWeeklyReset && chatMatch == nil && !appDrivenDismiss },
            set: { shown in
                guard !shown, !appDrivenDismiss, chatMatch == nil, appState.needsWeeklyReset else { return }
                appState.dismissWeeklyResetForThisWeek()
            }
        )) {
            WeeklyResetSheet(
                onSameWing: { Task { await appState.confirmSameWing() } },
                onSwitch: {
                    appState.dismissWeeklyResetForThisWeek()
                    selectedTab = .duo
                }
            )
            .presentationDetents([.medium])
        }
    }
}

#Preview {
    MainTabView()
        .environmentObject(AppState())
}
