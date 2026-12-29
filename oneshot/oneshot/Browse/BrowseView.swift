import SwiftUI
import Combine
import Realtime

// MARK: - View Model

@MainActor
final class BrowseViewModel: ObservableObject {
    @Published var duos: [DuoProfileDTO] = []
    @Published var currentIndex = 0
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var likedTargets: Set<UUID> = []

    private let service: BrowseService?
    private let likeService: LikeService?
    private let reportBlockService: ReportBlockService?
    private var activeDuoId: UUID?

    /// Live init — fetches from the canonical backend.
    init(service: BrowseService, likeService: LikeService, reportBlockService: ReportBlockService) {
        self.service = service
        self.likeService = likeService
        self.reportBlockService = reportBlockService
    }

    /// Sample init for SwiftUI previews / harnesses (no network).
    init(sampleDuos: [DuoProfileDTO]) {
        self.service = nil
        self.likeService = nil
        self.reportBlockService = nil
        self.duos = sampleDuos
    }

    var isExhausted: Bool { currentIndex >= duos.count }

    var currentDuo: DuoProfileDTO? {
        currentIndex < duos.count ? duos[currentIndex] : nil
    }

    /// Up to 3 cards from the current index, nearest first.
    var visibleCards: [(depth: Int, duo: DuoProfileDTO)] {
        guard currentIndex < duos.count else { return [] }
        let end = min(currentIndex + 3, duos.count)
        return (currentIndex..<end).map { (depth: $0 - currentIndex, duo: duos[$0]) }
    }

    func load() async {
        guard let service else { return } // sample VM: keep injected duos
        isLoading = true
        errorMessage = nil
        do {
            activeDuoId = try await service.currentActiveDuoId()
            duos = try await service.fetchBrowseableDuos()
            currentIndex = 0
            trackTopCardView()
        } catch {
            print("❌ Browse load error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// Like the top card: insert ONE like_intent for the current user, then advance.
    /// The DB triggers handle promotion to duo_like / match (we don't here).
    func like(_ duo: DuoProfileDTO) async {
        defer { advance() }
        guard let likeService, let from = activeDuoId else { return }
        do {
            _ = try await likeService.like(fromDuoId: from, targetDuoId: duo.id)
            likedTargets.insert(duo.id) // dup taps are a no-op (23505 handled in the service)
        } catch {
            print("❌ Like error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    /// Advance past the top card (a pass — no write).
    func advance() {
        guard currentIndex < duos.count else { return }
        currentIndex += 1
        trackTopCardView()
    }

    /// §10 profile_view — once per card as it becomes the top of the stack.
    private func trackTopCardView() {
        guard let duo = currentDuo else { return }
        Analytics.track(.profileView, ["duo_id": duo.id.uuidString])
    }

    /// Report a duo (trust & safety, §2). Files a `report` row; the card stays visible.
    /// Blocking is intentionally chat-only — in Browse, a pass already prevents a match.
    func report(_ duo: DuoProfileDTO, reason: ReportReason) async {
        guard let reportBlockService else { return }
        do {
            try await reportBlockService.report(targetDuoId: duo.id, reason: reason.rawValue)
        } catch {
            print("❌ Report error: \(error)")
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Browse View

struct BrowseView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var vm: BrowseViewModel
    @StateObject private var pendingVM: PendingLikesViewModel
    @State private var showPending = false

    /// Defaults to the live services; inject sample VMs for previews/harnesses.
    init(viewModel: BrowseViewModel? = nil, pendingViewModel: PendingLikesViewModel? = nil) {
        _vm = StateObject(wrappedValue: viewModel
            ?? BrowseViewModel(service: ServiceContainer.shared.browseService,
                               likeService: ServiceContainer.shared.likeService,
                               reportBlockService: ServiceContainer.shared.reportBlockService))
        _pendingVM = StateObject(wrappedValue: pendingViewModel
            ?? PendingLikesViewModel(service: ServiceContainer.shared.pendingLikesService,
                                     likeService: ServiceContainer.shared.likeService,
                                     browseService: ServiceContainer.shared.browseService))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                if vm.isLoading {
                    ProgressView()
                } else if let msg = vm.errorMessage, vm.duos.isEmpty {
                    BrowseMessageView(systemImage: "exclamationmark.triangle",
                                      title: "Couldn't load duos", subtitle: msg)
                } else if vm.isExhausted {
                    BrowseEmptyView()
                } else {
                    BrowseCardStack(vm: vm)
                }
            }
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Active-duo switcher (§2): which duo you browse / like / match as.
                ToolbarItem(placement: .topBarLeading) {
                    ActiveDuoSwitcher()
                }
                // Pending-likes tray entry point + count badge (§7 step 5).
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPending = true } label: {
                        Image(systemName: "heart.text.square")
                            .overlay(alignment: .topTrailing) {
                                if pendingVM.count > 0 {
                                    Text("\(pendingVM.count)")
                                        .font(.caption2.bold())
                                        .foregroundColor(.white)
                                        .padding(4)
                                        .background(Color.red, in: Circle())
                                        .offset(x: 8, y: -8)
                                }
                            }
                    }
                }
            }
            // Re-runs whenever the active duo changes (§4.4 active-duo scoping).
            .task(id: appState.currentDuo?.id) {
                await vm.load()
                await pendingVM.load()
                await listenForPartnerLikes()
            }
            .refreshable { await vm.load(); await pendingVM.load() }
            .sheet(isPresented: $showPending, onDismiss: { Task { await pendingVM.load() } }) {
                PendingLikesView(vm: pendingVM)
            }
        }
    }
}

extension BrowseView {
    /// Live pending-likes badge (§8): refresh the tray when my partner likes a duo.
    /// Lives inside the `.task(id:)` above, so it's cancelled on disappear / duo switch.
    fileprivate func listenForPartnerLikes() async {
        guard let duoId = appState.currentDuo?.id else { return }
        let service = ServiceContainer.shared.pendingLikesService
        let channel = service.channel(activeDuoId: duoId)
        let stream = service.intentInserts(on: channel, activeDuoId: duoId)
        await channel.subscribe()
        for await _ in stream {
            await pendingVM.load()
        }
        await channel.unsubscribe()
    }
}

// MARK: - Card Stack

struct BrowseCardStack: View {
    @ObservedObject var vm: BrowseViewModel
    @State private var topOffset: CGSize = .zero

    // Report reason picker + a light "sent" acknowledgement. (Blocking lives in Chat, §2 —
    // in Browse a pass already prevents a match; report covers Guideline 1.2 content flagging.)
    @State private var showReportReasons = false
    @State private var showReportSent = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                ForEach(vm.visibleCards.reversed(), id: \.duo.id) { item in
                    BrowseDuoCard(
                        duo: item.duo,
                        // Only the top card is interactive — no menu on the cards behind it.
                        onReport: item.depth == 0 ? { showReportReasons = true } : nil
                    )
                        .scaleEffect(item.depth == 0 ? 1 : 1 - CGFloat(item.depth) * 0.04)
                        .offset(y: CGFloat(item.depth) * 10)
                        .offset(item.depth == 0 ? topOffset : .zero)
                        .rotationEffect(.degrees(item.depth == 0 ? Double(topOffset.width / 20) : 0))
                        .gesture(item.depth == 0 ? dragGesture : nil)
                        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: topOffset)
                        .animation(.easeInOut, value: vm.currentIndex)
                }
            }
            // Report reason picker.
            .confirmationDialog("Report this duo",
                                isPresented: $showReportReasons, titleVisibility: .visible) {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.rawValue) {
                        if let duo = vm.currentDuo {
                            Task { await vm.report(duo, reason: reason); showReportSent = true }
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Report sent", isPresented: $showReportSent) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Thanks — our team will take a look. Block this duo too if you'd like it hidden.")
            }

            // Pass / Like actions. A drag also just advances (pass) for now.
            HStack(spacing: 40) {
                Button {
                    vm.advance()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.gray)
                        .frame(width: 64, height: 64)
                        .background(.ultraThickMaterial).clipShape(Circle())
                }

                Button {
                    if let duo = vm.currentDuo { Task { await vm.like(duo) } }
                } label: {
                    // CLAUDE.md §9 copy: "Like"
                    Label("Like", systemImage: "heart.fill")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 28).frame(height: 64)
                        .background(.uchicagoMaroon.gradient).clipShape(Capsule())
                }
            }
        }
        .padding()
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { topOffset = $0.translation }
            .onEnded { value in
                let threshold: CGFloat = 100
                if abs(value.translation.width) > threshold {
                    // Fling the card off, then advance (no like action yet).
                    withAnimation(.easeOut(duration: 0.25)) {
                        topOffset = CGSize(width: value.translation.width > 0 ? 600 : -600,
                                           height: value.translation.height)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        vm.advance()
                        topOffset = .zero
                    }
                } else {
                    withAnimation { topOffset = .zero }
                }
            }
    }
}

// MARK: - Duo Card

struct BrowseDuoCard: View {
    let duo: DuoProfileDTO
    /// Report action — provided only for the interactive top card (§2). Block is chat-only.
    var onReport: (() -> Void)? = nil

    /// Storage paths resolved to signed, expiring URLs (keyed by the stored ref).
    @State private var resolvedURLs: [String: URL] = [:]

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                photosView

                LinearGradient(colors: [.clear, .black.opacity(0.65)],
                               startPoint: .center, endPoint: .bottom)

                // Overflow menu (report) — top card only.
                if let onReport {
                    safetyMenu(onReport: onReport)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(16)
                }

                VStack(alignment: .leading, spacing: 10) {
                    // CLAUDE.md §9 browse line
                    Text(Copy.browseLine)
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())

                    if let bio = duo.bio, !bio.isEmpty {
                        Text(bio)
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(3)
                    }
                }
                .padding(20)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 5)
        }
        .task(id: duo.id) {
            await resolvePhotos()
        }
    }

    /// Duo photos — shown side-by-side (one per member) to read as a pair.
    /// Entries in `photos[]` are Storage PATHS resolved to signed, expiring URLs
    /// (CLAUDE.md §4). TRANSITION: legacy seed rows hold public `http` URLs; those
    /// are used as-is (see `photoURL(for:)`).
    @ViewBuilder private var photosView: some View {
        let refs = Array(duo.photos.prefix(2))
        let urls = refs.compactMap { resolvedURLs[$0] }
        if urls.isEmpty {
            placeholder
        } else {
            HStack(spacing: 0) {
                ForEach(Array(urls.enumerated()), id: \.offset) { _, url in
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        placeholder
                    }
                }
            }
        }
    }

    /// Resolve stored photo refs to loadable URLs when the card appears.
    /// - Storage path  → signed, expiring URL via DuoPhotoService (private bucket).
    /// - `http` URL    → used as-is (TRANSITION fallback for legacy seed data).
    /// TODO(§4): drop the `http` branch once seed duos carry real uploaded paths.
    private func resolvePhotos() async {
        let service = ServiceContainer.shared.duoPhotoService
        for ref in duo.photos.prefix(2) where resolvedURLs[ref] == nil {
            if ref.hasPrefix("http") {
                resolvedURLs[ref] = URL(string: ref)
            } else if let url = try? await service.signedURL(forPath: ref) {
                resolvedURLs[ref] = url
            }
        }
    }

    private var placeholder: some View {
        LinearGradient(colors: [.uchicagoMaroon.opacity(0.75), .uchicagoMaroonLight.opacity(0.75)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(
                Image(systemName: "person.2.fill")
                    .font(.system(size: 72))
                    .foregroundColor(.white.opacity(0.85))
            )
    }

    /// Report overflow menu shown on the top card (App Store Guideline 1.2 content flagging).
    private func safetyMenu(onReport: @escaping () -> Void) -> some View {
        Menu {
            Button { onReport() } label: { Label("Report", systemImage: "flag") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
        }
    }
}

// MARK: - Empty / message states

struct BrowseEmptyView: View {
    var body: some View {
        BrowseMessageView(systemImage: "checkmark.circle",
                          title: Copy.Browse.emptyTitle,
                          subtitle: Copy.Browse.emptySubtitle)
    }
}

struct BrowseMessageView: View {
    let systemImage: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 60))
                .foregroundStyle(.uchicagoMaroon.gradient)
            Text(title).font(.title2.bold())
            Text(subtitle)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

#Preview {
    BrowseView(viewModel: BrowseViewModel(sampleDuos: [
        DuoProfileDTO(id: UUID(), memberA: UUID(), memberB: UUID(), photos: [],
                      bio: "Coffee snobs who will out-talk your group chat.",
                      activeWeek: 0, reliabilityScore: 0, status: "active", createdAt: Date()),
        DuoProfileDTO(id: UUID(), memberA: UUID(), memberB: UUID(), photos: [],
                      bio: "Hiking, board games, and questionable karaoke.",
                      activeWeek: 0, reliabilityScore: 0, status: "active", createdAt: Date())
    ]), pendingViewModel: PendingLikesViewModel(sample: []))
}
