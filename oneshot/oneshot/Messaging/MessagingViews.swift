import SwiftUI
import Combine
import Supabase
import Realtime
import CoreLocation

// MARK: - Matches list

/// A match plus the other duo's profile, for the list row.
struct MatchRowData: Identifiable, Equatable {
    let match: DuoMatchDTO
    let otherDuo: DuoProfileDTO?
    var id: UUID { match.id }
    static func == (l: MatchRowData, r: MatchRowData) -> Bool { l.match == r.match }
}

@MainActor
final class MatchListViewModel: ObservableObject {
    @Published var rows: [MatchRowData] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let matchService: MatchService
    init(matchService: MatchService) { self.matchService = matchService }

    /// Active matches for the ACTIVE duo (§4.4), each with the other duo resolved.
    func load(activeDuoId: UUID?) async {
        guard let activeDuoId else { rows = []; return }
        if rows.isEmpty { isLoading = true }
        errorMessage = nil
        do {
            let matches = try await matchService.fetchActiveMatches()
            var out: [MatchRowData] = []
            for m in matches {
                let otherId = m.duoA == activeDuoId ? m.duoB : m.duoA
                out.append(MatchRowData(match: m, otherDuo: try? await matchService.fetchDuo(id: otherId)))
            }
            rows = out
        } catch {
            // Superseded by a newer reload (duo switch / live update) — not a real failure.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                isLoading = false
                return
            }
            print("❌ Matches load error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct MatchListView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var vm = MatchListViewModel(matchService: ServiceContainer.shared.matchService)

    private struct ReloadKey: Equatable { let duo: UUID?; let version: Int }

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading {
                    ProgressView()
                } else if vm.rows.isEmpty, let error = vm.errorMessage {
                    // A failed load is NOT "No matches yet".
                    LoadErrorView(title: Copy.AppShell.matchesLoadFailedTitle,
                                  subtitle: Copy.AppShell.matchesLoadFailedSubtitle,
                                  detail: error) {
                        Task { await vm.load(activeDuoId: appState.currentDuo?.id) }
                    }
                } else if vm.rows.isEmpty {
                    BrowseMessageView(systemImage: "heart.slash",
                                      title: Copy.Matches.emptyTitle,
                                      subtitle: Copy.Matches.emptySubtitle)
                } else {
                    List(vm.rows) { row in
                        NavigationLink {
                            MatchChatView(matchId: row.id)
                        } label: {
                            HStack(spacing: 14) {
                                DuoPhotoThumb(photoRef: row.otherDuo?.photos.first)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Copy.matchToast).font(.headline)
                                    Text((row.otherDuo?.bio?.isEmpty == false ? row.otherDuo?.bio : nil)
                                         ?? Copy.Matches.openChat)
                                        .font(.subheadline).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(Copy.Matches.title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ActiveDuoSwitcher() }
            }
            // Reload on active-duo switch and on every live match insert.
            .task(id: ReloadKey(duo: appState.currentDuo?.id, version: appState.matchesVersion)) {
                await vm.load(activeDuoId: appState.currentDuo?.id)
            }
            .refreshable { await vm.load(activeDuoId: appState.currentDuo?.id) }
            // Refresh failed while we still have rows: keep them, surface the error.
            .onChange(of: vm.errorMessage) { error in
                guard let error, !vm.rows.isEmpty else { return }
                appState.toast = error
            }
        }
    }
}

// MARK: - Chat (live via Realtime)

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessageDTO] = []
    @Published var draft = ""
    @Published var isLoading = false
    /// Surfaced to the app toast by the view, then cleared.
    @Published var errorMessage: String?

    /// Set once the current user blocks this match, so the view can pop itself.
    @Published var didBlock = false
    /// The match's pinned venue (0012), live via match UPDATEs.
    @Published var meetupSpot: MeetupSpot?
    /// The match is no longer active (cancelled by a block/leave, or completed):
    /// the composer is disabled with an explanation instead of sends failing silently.
    @Published var matchEnded = false

    let matchId: UUID
    let myUserId: UUID?
    private let service: ChatService
    private let reportBlockService: ReportBlockService
    private var channel: RealtimeChannelV2?
    private var listenTask: Task<Void, Never>?
    private var matchTask: Task<Void, Never>?
    /// Set by stop(); a start() still in flight must not subscribe afterwards.
    private var stopped = false
    private let matchService = ServiceContainer.shared.matchService

    init(matchId: UUID, service: ChatService, myUserId: UUID?, reportBlockService: ReportBlockService) {
        self.matchId = matchId
        self.service = service
        self.myUserId = myUserId
        self.reportBlockService = reportBlockService
    }

    func isMine(_ m: ChatMessageDTO) -> Bool { m.senderUserId == myUserId }

    /// Load history, then subscribe to live inserts + match updates (§8).
    func start() async {
        stopped = false
        isLoading = true
        do { messages = try await service.loadMessages(matchId: matchId) }
        catch {
            print("❌ Chat load error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
        meetupSpot = try? await matchService.fetchMeetupSpot(matchId: matchId)
        if let status = try? await matchService.fetchMatchStatus(matchId: matchId) {
            matchEnded = status != "active"
        }
        // Dismissed while loading: stop() saw no channel, so don't create one now.
        guard !stopped, channel == nil else { return }

        let ch = service.channel(matchId: matchId)
        channel = ch
        // Register the postgres-change listeners BEFORE subscribing.
        let matchStream = matchService.matchRowUpdates(on: ch, matchId: matchId)
        matchTask = Task { [weak self] in
            for await row in matchStream {
                guard let self else { return }
                self.meetupSpot = row.spot.isSet ? row.spot : nil
                self.matchEnded = !row.isActive
            }
        }
        let stream = service.messageInserts(on: ch, matchId: matchId)
        listenTask = Task { [weak self] in
            for await msg in stream {
                guard let self else { continue }
                if !self.messages.contains(where: { $0.id == msg.id }) {
                    self.messages.append(msg)
                }
            }
        }
        do {
            try await ch.subscribeWithError()
        } catch {
            print("❌ Chat Realtime subscribe failed: \(error)")
            if !stopped { errorMessage = Copy.AppShell.chatLiveUpdatesFailed }
        }
        // Dismissed while subscribing: stop() already ran, so close it here.
        if stopped {
            await ch.unsubscribe()
            if channel === ch { channel = nil }
        }
    }

    func setMeetupSpot(_ place: Place) async {
        do {
            try await matchService.setMeetupSpot(matchId: matchId, place: place)
            meetupSpot = MeetupSpot(name: place.name, address: place.address,
                                    lat: place.coordinate.latitude, lng: place.coordinate.longitude)
        } catch {
            print("❌ Set meetup spot error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    func send() async {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !matchEnded else { return }
        draft = ""
        do {
            let msg = try await service.sendMessage(matchId: matchId, body: body)
            // Realtime will also deliver our own insert; dedup by id.
            if !messages.contains(where: { $0.id == msg.id }) { messages.append(msg) }
        } catch {
            print("❌ Send message error: \(error)")
            errorMessage = error.localizedDescription
            draft = body
            // A send rejected because the match just ended: reflect it right away.
            if let status = try? await matchService.fetchMatchStatus(matchId: matchId), status != "active" {
                matchEnded = true
            }
        }
    }

    /// Block the other duo and cancel this match (§2). On success, signal the view to pop;
    /// on failure stay in the chat with a visible error.
    func block() async {
        do {
            try await reportBlockService.blockMatch(matchId: matchId)
            await stop() // tear down the Realtime subscription before we leave
            didBlock = true
        } catch {
            print("❌ Chat block error: \(error)")
            errorMessage = "\(Copy.AppShell.blockFailed) (\(error.localizedDescription))"
        }
    }

    /// Report the other duo (keeps the chat open). Returns true only if it was sent.
    func report(reason: ReportReason) async -> Bool {
        do {
            try await reportBlockService.reportMatch(matchId: matchId, reason: reason)
            return true
        } catch {
            print("❌ Chat report error: \(error)")
            errorMessage = "\(Copy.AppShell.reportFailed) (\(error.localizedDescription))"
            return false
        }
    }

    /// Unsubscribe on view disappear (§8).
    func stop() async {
        stopped = true
        listenTask?.cancel()
        listenTask = nil
        matchTask?.cancel()
        matchTask = nil
        if let channel {
            self.channel = nil
            await channel.unsubscribe()
        }
    }
}

struct MatchChatView: View {
    @StateObject private var vm: ChatViewModel
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    // Two-step block confirmation (§2): dialog → "are you sure" → block + leave.
    @State private var showBlockStep1 = false
    @State private var showBlockStep2 = false
    @State private var showReportReasons = false
    @State private var showReportSent = false
    @State private var showCheckIn = false
    @State private var showSpotPicker = false

    init(matchId: UUID) {
        _vm = StateObject(wrappedValue: ChatViewModel(
            matchId: matchId,
            service: ServiceContainer.shared.chatService,
            myUserId: ServiceContainer.shared.authService.currentUserId,
            reportBlockService: ServiceContainer.shared.reportBlockService
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            MeetupSpotBanner(spot: vm.meetupSpot) { showSpotPicker = true }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(vm.messages) { msg in
                            ChatMessageBubble(text: msg.body, isMine: vm.isMine(msg))
                                .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: vm.messages.count) { _ in
                    if let last = vm.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            Divider()

            if vm.matchEnded {
                Text(Copy.AppShell.matchEnded)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                HStack(spacing: 10) {
                    TextField("Message", text: $vm.draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button {
                        Task { await vm.send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.uchicagoMaroon.gradient)
                    }
                    .disabled(vm.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
            }
        }
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Check-in is chat-triggered (§7 step 8): you agree a time in chat, then open the code.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCheckIn = true
                } label: {
                    Image(systemName: "checkmark.circle")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showReportReasons = true } label: { Label("Report", systemImage: "flag") }
                    Button(role: .destructive) { showBlockStep1 = true } label: {
                        Label("Block", systemImage: "hand.raised")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        // Step 1: initial block confirmation.
        .confirmationDialog("Block this duo?",
                            isPresented: $showBlockStep1, titleVisibility: .visible) {
            Button("Block", role: .destructive) { showBlockStep2 = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also ends your match and closes this chat.")
        }
        // Step 2: "are you sure" — the second confirmation.
        .alert("Are you sure?", isPresented: $showBlockStep2) {
            Button("Block", role: .destructive) { Task { await vm.block() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Blocking is permanent — you won't be able to match or chat with this duo again.")
        }
        // Report reason picker.
        .confirmationDialog("Report this duo",
                            isPresented: $showReportReasons, titleVisibility: .visible) {
            ForEach(ReportReason.allCases) { reason in
                Button(reason.rawValue) {
                    Task { if await vm.report(reason: reason) { showReportSent = true } }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Report sent", isPresented: $showReportSent) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Thanks — our team will take a look. Block this duo too if you'd like to end the match.")
        }
        // Chat-triggered check-in sheet.
        .sheet(isPresented: $showCheckIn) {
            CheckInView(matchId: vm.matchId)
        }
        .sheet(isPresented: $showSpotPicker) {
            MeetupSpotPicker { place in Task { await vm.setMeetupSpot(place) } }
        }
        // Leave the chat once the block goes through.
        .onChange(of: vm.didBlock) { blocked in if blocked { dismiss() } }
        // Errors go to the app toast (drawn above sheets, CLAUDE.md §6).
        .onChange(of: vm.errorMessage) { error in
            guard let error else { return }
            appState.toast = error
            vm.errorMessage = nil
        }
        .task { await vm.start() }
        .onDisappear { Task { await vm.stop() } }
    }
}

struct ChatMessageBubble: View {
    let text: String
    let isMine: Bool

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 40) }
            Text(text)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(isMine ? Color.uchicagoMaroon : Color(.secondarySystemBackground))
                .foregroundColor(isMine ? .white : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            if !isMine { Spacer(minLength: 40) }
        }
    }
}
