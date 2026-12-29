import SwiftUI
import Combine
import Supabase
import Realtime

// MARK: - Matches list

@MainActor
final class MatchListViewModel: ObservableObject {
    @Published var matches: [DuoMatchDTO] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let matchService: MatchService
    init(matchService: MatchService) { self.matchService = matchService }

    func load() async {
        isLoading = true
        errorMessage = nil
        do { matches = try await matchService.fetchActiveMatches() }
        catch {
            print("❌ Matches load error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct MatchListView: View {
    @StateObject private var vm = MatchListViewModel(matchService: ServiceContainer.shared.matchService)

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading {
                    ProgressView()
                } else if vm.matches.isEmpty {
                    BrowseMessageView(systemImage: "heart.slash",
                                      title: "No matches yet",
                                      subtitle: "When two duos like each other, they'll show up here.")
                } else {
                    List(vm.matches) { match in
                        NavigationLink {
                            MatchChatView(matchId: match.id)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "person.2.fill")
                                    .foregroundStyle(.uchicagoMaroon.gradient)
                                    .frame(width: 40, height: 40)
                                    .background(Color(.secondarySystemBackground))
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    // CLAUDE.md §9 match copy
                                    Text("You matched — say hi?").font(.headline)
                                    Text("Tap to open the chat")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Matches")
            .task { await vm.load() }
            .refreshable { await vm.load() }
        }
    }
}

// MARK: - Chat (live via Realtime)

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessageDTO] = []
    @Published var draft = ""
    @Published var isLoading = false
    @Published var errorMessage: String?

    /// Set once the current user blocks this match, so the view can pop itself.
    @Published var didBlock = false

    let matchId: UUID
    let myUserId: UUID?
    private let service: ChatService
    private let reportBlockService: ReportBlockService
    private var channel: RealtimeChannelV2?
    private var listenTask: Task<Void, Never>?

    init(matchId: UUID, service: ChatService, myUserId: UUID?, reportBlockService: ReportBlockService) {
        self.matchId = matchId
        self.service = service
        self.myUserId = myUserId
        self.reportBlockService = reportBlockService
    }

    func isMine(_ m: ChatMessageDTO) -> Bool { m.senderUserId == myUserId }

    /// Load history, then subscribe to live inserts (§8).
    func start() async {
        isLoading = true
        do { messages = try await service.loadMessages(matchId: matchId) }
        catch {
            print("❌ Chat load error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false

        let ch = service.channel(matchId: matchId)
        channel = ch
        // Register the postgres-change listener BEFORE subscribing.
        let stream = service.messageInserts(on: ch, matchId: matchId)
        listenTask = Task { [weak self] in
            for await msg in stream {
                guard let self else { continue }
                if !self.messages.contains(where: { $0.id == msg.id }) {
                    self.messages.append(msg)
                }
            }
        }
        await ch.subscribe()
    }

    func send() async {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        draft = ""
        do {
            let msg = try await service.sendMessage(matchId: matchId, body: body)
            // Realtime will also deliver our own insert; dedup by id.
            if !messages.contains(where: { $0.id == msg.id }) { messages.append(msg) }
        } catch {
            print("❌ Send message error: \(error)")
            errorMessage = error.localizedDescription
            draft = body
        }
    }

    /// Block the other duo and cancel this match (§2). On success, signal the view to pop.
    func block() async {
        do {
            try await reportBlockService.blockMatch(matchId: matchId)
            await stop() // tear down the Realtime subscription before we leave
            didBlock = true
        } catch {
            print("❌ Chat block error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    /// Report the other duo (keeps the chat open).
    func report(reason: ReportReason) async {
        do { try await reportBlockService.reportMatch(matchId: matchId, reason: reason) }
        catch {
            print("❌ Chat report error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    /// Unsubscribe on view disappear (§8).
    func stop() async {
        listenTask?.cancel()
        listenTask = nil
        if let channel {
            await channel.unsubscribe()
            self.channel = nil
        }
    }
}

struct MatchChatView: View {
    @StateObject private var vm: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    // Two-step block confirmation (§2): dialog → "are you sure" → block + leave.
    @State private var showBlockStep1 = false
    @State private var showBlockStep2 = false
    @State private var showReportReasons = false
    @State private var showReportSent = false
    @State private var showCheckIn = false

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
                Button(reason.rawValue) { Task { await vm.report(reason: reason); showReportSent = true } }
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
        // Leave the chat once the block goes through.
        .onChange(of: vm.didBlock) { blocked in if blocked { dismiss() } }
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
