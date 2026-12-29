import Foundation
import SwiftUI
import Combine
import Realtime

// MARK: - App State
/// App-wide session state against the canonical Roomeet backend only
/// (app_user / duo_profile / match). Feature screens own their own view models;
/// this holds identity (who am I, which duo am I acting as) and app-level
/// Realtime (match banner, own app_user row).
@MainActor
final class AppState: ObservableObject {
    // MARK: - Identity

    /// My active duos (from `my_duos()`), oldest first.
    @Published private(set) var myDuos: [MyDuo] = []
    /// The duo I browse / like / match as (app_user.active_duo_id, §4.4).
    @Published private(set) var currentDuo: MyDuo?
    @Published private(set) var myName: String?

    /// True until the persisted session is restored and (if signed in) duos loaded.
    @Published var isRestoringSession = true

    /// Whether my duos have been read from the server for this session. RootView only
    /// shows create/join when this is `.loaded` AND I have no duo — never on a failed
    /// or in-flight load (that used to send signed-in users to "Find Your Duo").
    enum DuoLoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }
    @Published private(set) var duoLoadState: DuoLoadState = .idle

    // MARK: - UI state

    @Published var isLoading = false
    /// Inline error for the screen that triggered it (duo setup, edit duo).
    @Published var errorMessage: String?
    /// Transient app-wide toast (CLAUDE.md §6: surface errors to a toast).
    @Published var toast: String?

    /// Invite code the creator is sharing while waiting for a partner to accept.
    @Published var activeInviteCode: String?

    /// Live "It's a match" banner (set by the app-level match observer).
    @Published var matchBanner: MatchBannerData?
    /// Set by the banner's "Say hi"; MainTabView opens that chat and clears it.
    @Published var requestedChatMatchId: UUID?
    /// Bumped on every live match insert/update so match lists can refresh.
    @Published private(set) var matchesVersion = 0

    /// Storage PATHS in the active duo's photos[] (signed at render time, §4.7).
    @Published var activeDuoPhotos: [String] = []
    @Published var isUploadingDuoPhoto = false

    /// Bumped when the weekly-reset prompt is dismissed so the computed flag re-evaluates.
    @Published private var weeklyResetTick = 0

    // MARK: - Realtime

    private var matchChannel: RealtimeChannelV2?
    private var matchTask: Task<Void, Never>?
    private var shownMatchIds: Set<UUID> = []
    private var observingDuoId: UUID?

    private var appUserChannel: RealtimeChannelV2?
    private var appUserTask: Task<Void, Never>?

    /// In-flight user-data load, shared by concurrent callers (cold start, RootView, login).
    private var loadTask: Task<Void, Never>?
    /// Bumped on sign-out so late async work (e.g. a match banner being built) is dropped.
    private var sessionGeneration = 0
    private var authCancellable: AnyCancellable?

    private let services = ServiceContainer.shared

    // MARK: - Init

    init() {
        // Any sign-out — user-initiated or server-driven (revoked token, deleted
        // account; see AuthService's auth listener) — wipes per-user state.
        authCancellable = services.authService.$isAuthenticated
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] authed in
                guard !authed else { return }
                Task { @MainActor in self?.resetUserState() }
            }
        Task { await checkAuthAndLoadData() }
    }

    var isSignedIn: Bool { services.authService.isAuthenticated }

    // MARK: - Session

    /// Await session restore FIRST, then load duos (avoids the cold-start race).
    func checkAuthAndLoadData() async {
        await services.authService.checkSession()
        if services.authService.isAuthenticated {
            await loadUserData()
        }
        isRestoringSession = false
    }

    /// Called after sign-in / sign-up and on cold start. Concurrent calls share one load.
    func loadUserData() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { await performLoadUserData() }
        loadTask = task
        await task.value
        if loadTask == task { loadTask = nil }
    }

    /// RootView calls this whenever it sees a signed-in user with nothing loaded yet
    /// (e.g. a sign-in path that didn't call loadUserData itself).
    func loadUserDataIfNeeded() async {
        guard services.authService.isAuthenticated, duoLoadState == .idle else { return }
        await loadUserData()
    }

    /// Retry button on the load-error screen.
    func retryLoadUserData() async {
        duoLoadState = .idle
        await loadUserData()
    }

    private func performLoadUserData() async {
        isLoading = true
        defer { isLoading = false }
        if duoLoadState != .loaded { duoLoadState = .loading }
        if let me = services.authService.currentUserId {
            Analytics.identify(me)
            startAppUserObserver(userId: me)
        }
        let generation = sessionGeneration
        let name = try? await services.duoService.myName()
        guard generation == sessionGeneration else { return }
        myName = name
        await refreshDuos()
    }

    /// Re-read my duos + active duo from the server and reconcile local state.
    /// Self-heals: if active_duo_id is missing/stale but I still have duos, pick the newest.
    /// On failure before the first successful load, enter `.failed` (RootView shows
    /// Retry) instead of letting a nil currentDuo route to duo setup.
    @discardableResult
    func refreshDuos() async -> Bool {
        let generation = sessionGeneration
        do {
            let duos = try await services.duoService.myDuos()
            var activeId = try await services.browseService.currentActiveDuoId()
            if !duos.contains(where: { $0.id == activeId }), let fallback = duos.last {
                try await services.duoService.setActiveDuo(fallback.id)
                activeId = fallback.id
            }
            guard generation == sessionGeneration else { return false } // signed out meanwhile
            myDuos = duos
            applyActiveDuo(duos.first { $0.id == activeId })
            duoLoadState = .loaded
            return true
        } catch {
            guard generation == sessionGeneration else { return false }
            print("❌ Refresh duos error: \(error)")
            if duoLoadState == .loaded {
                toast = error.localizedDescription   // keep showing what we have
            } else {
                duoLoadState = .failed(error.localizedDescription)
            }
            return false
        }
    }

    private func applyActiveDuo(_ duo: MyDuo?) {
        let changed = duo?.id != currentDuo?.id
        currentDuo = duo
        activeDuoPhotos = duo?.photos ?? []
        // Also (re)start if a previous subscribe failed and dropped the channel.
        guard changed || (duo != nil && matchChannel == nil) else { return }
        if let duo {
            startMatchObserver(activeDuoId: duo.id)
        } else {
            stopMatchObserver()
        }
    }

    func signOut() async {
        do {
            // AuthService clears its local auth state even when this throws (offline).
            try await services.authService.signOut()
        } catch {
            print("⚠️ Sign out: server call failed, local session cleared: \(error)")
        }
        resetUserState()
    }

    /// Wipe ALL per-user state. Idempotent; also runs on server-driven sign-out.
    private func resetUserState() {
        sessionGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        stopMatchObserver()   // also cancels any in-flight match-banner work
        stopAppUserObserver()
        Analytics.reset()
        myDuos = []
        currentDuo = nil
        myName = nil
        duoLoadState = .idle
        isLoading = false
        errorMessage = nil
        toast = nil
        activeInviteCode = nil
        matchBanner = nil
        requestedChatMatchId = nil
        matchesVersion = 0
        activeDuoPhotos = []
        isUploadingDuoPhoto = false
        shownMatchIds = []
    }

    func deleteAccount() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await services.duoService.deleteMyAccount()
            await signOut()
        } catch {
            print("❌ Delete account error: \(error)")
            toast = error.localizedDescription
            // Some duos may already be gone; show the real state instead of a stale list.
            await refreshDuos()
        }
    }

    func updateName(_ name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try await services.duoService.updateMyName(trimmed)
            myName = trimmed
            return true
        } catch {
            toast = error.localizedDescription
            return false
        }
    }

    // MARK: - Active duo switcher (§2)

    func switchActiveDuo(to duo: MyDuo) async {
        guard duo.id != currentDuo?.id else { return }
        do {
            try await services.duoService.setActiveDuo(duo.id)
            applyActiveDuo(duo)
            Analytics.track(.activeDuoSwitched, ["duo_id": duo.id.uuidString])
        } catch {
            print("❌ Switch duo error: \(error)")
            toast = error.localizedDescription
        }
    }

    /// Leave a duo (§2: cancel matches, delete duo). Falls back to another duo if I have one;
    /// otherwise currentDuo becomes nil and RootView shows create/join.
    func leaveDuo(_ duo: MyDuo) async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await services.duoService.leaveDuo(duo)
            await refreshDuos()
        } catch {
            print("❌ Leave duo error: \(error)")
            toast = error.localizedDescription
        }
    }

    // MARK: - Weekly reset (§9 "New week — same wing or switching it up?")

    var needsWeeklyReset: Bool {
        _ = weeklyResetTick
        guard let duo = currentDuo else { return false }
        let week = WeekKey.current
        return duo.activeWeek != week && dismissedWeek(for: duo.id) != week
    }

    /// "Same wing": stamp this week on the active duo.
    func confirmSameWing() async {
        guard let duo = currentDuo else { return }
        do {
            try await services.duoService.confirmWeek(duoId: duo.id)
            await refreshDuos()
        } catch {
            toast = error.localizedDescription
        }
        dismissWeeklyResetForThisWeek()
    }

    /// "Switch it up" (or swipe away): don't ask again for this duo this week.
    func dismissWeeklyResetForThisWeek() {
        guard let duo = currentDuo else { return }
        UserDefaults.standard.set(WeekKey.current, forKey: "weeklyResetDismissed.\(duo.id)")
        weeklyResetTick += 1
    }

    private func dismissedWeek(for duoId: UUID) -> Int {
        UserDefaults.standard.integer(forKey: "weeklyResetDismissed.\(duoId)")
    }

    // MARK: - Duo invite flow (invite-code)

    func createInvite() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let invite = try await services.duoInviteService.createInvite()
            activeInviteCode = invite.code
        } catch {
            print("❌ Create invite error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    /// Accepter: enter a code to join. Creates the duo and makes it active.
    func acceptInvite(code: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let duo = try await services.duoInviteService.acceptInvite(code: code)
            await landInDuo(duo.id)
        } catch {
            print("❌ Accept invite error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    /// Creator: after sharing the code, check whether the partner accepted.
    @discardableResult
    func confirmInviteAccepted() async -> Bool {
        guard let code = activeInviteCode else { return false }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            if let duo = try await services.duoInviteService.confirmInviteAccepted(code: code) {
                await landInDuo(duo.id)
                return true
            }
            errorMessage = "Waiting for your friend to accept the code…"
            return false
        } catch {
            print("❌ Confirm invite error: \(error)")
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelInviteFlow() {
        activeInviteCode = nil
        errorMessage = nil
    }

    /// A duo was just formed (and set active by DuoInviteService): stamp this week so the
    /// weekly prompt doesn't fire on a brand-new duo, then reload.
    private func landInDuo(_ duoId: UUID) async {
        let wasFirstDuo = myDuos.isEmpty
        activeInviteCode = nil
        try? await services.duoService.confirmWeek(duoId: duoId)
        await refreshDuos()
        if wasFirstDuo, currentDuo != nil {
            Analytics.track(.onboardComplete)
        }
    }

    // MARK: - Active-duo photos (duo_profile.photos[])

    func loadActiveDuoPhotos() async {
        do {
            activeDuoPhotos = (try await services.browseService.fetchActiveDuo())?.photos ?? []
        } catch {
            print("❌ Load active-duo photos error: \(error)")
        }
    }

    /// Upload to the ACTIVE duo. Reads photos[] fresh to respect the max-6 cap and not
    /// clobber a photo the partner added concurrently.
    func addActiveDuoPhoto(_ image: UIImage) async {
        guard let duoId = currentDuo?.id else {
            errorMessage = "You need an active duo to add photos."
            return
        }
        isUploadingDuoPhoto = true
        defer { isUploadingDuoPhoto = false }
        do {
            let existing = (try await services.browseService.fetchActiveDuo())?.photos ?? []
            activeDuoPhotos = try await services.duoPhotoService.addPhoto(image, toDuo: duoId, existingPhotos: existing)
        } catch {
            print("❌ Add duo photo error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    func removeActiveDuoPhoto(_ path: String) async {
        guard let duoId = currentDuo?.id else {
            errorMessage = "You need an active duo to remove photos."
            return
        }
        isUploadingDuoPhoto = true
        defer { isUploadingDuoPhoto = false }
        do {
            let existing = (try await services.browseService.fetchActiveDuo())?.photos ?? []
            activeDuoPhotos = try await services.duoPhotoService.removePhoto(path, fromDuo: duoId, existingPhotos: existing)
        } catch {
            print("❌ Remove duo photo error: \(error)")
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Live match observer (Realtime, §8)

    func startMatchObserver(activeDuoId: UUID) {
        if observingDuoId == activeDuoId, matchChannel != nil { return }
        stopMatchObserver()
        observingDuoId = activeDuoId

        let channel = services.matchService.matchChannel(activeDuoId: activeDuoId)
        matchChannel = channel
        // Register inserts + updates (§8) before subscribing.
        let stream = services.matchService.matchChanges(on: channel, activeDuoId: activeDuoId)
        let generation = sessionGeneration
        matchTask = Task { [weak self] in
            for await change in stream {
                guard let self, !Task.isCancelled else { return }
                switch change {
                case .inserted(let match):
                    await self.handleMatchInsert(match, activeDuoId: activeDuoId, generation: generation)
                case .updated(let match):
                    self.handleMatchUpdate(match, activeDuoId: activeDuoId)
                }
            }
        }
        Task { [weak self] in
            do {
                try await channel.subscribeWithError()
            } catch {
                print("❌ Match Realtime subscribe failed for duo \(activeDuoId): \(error)")
                // Drop the dead channel so the next active-duo apply can retry.
                guard let self, self.matchChannel === channel else { return }
                self.stopMatchObserver()
            }
        }
    }

    func stopMatchObserver() {
        matchTask?.cancel()
        matchTask = nil
        if let channel = matchChannel {
            Task { await channel.unsubscribe() }
            matchChannel = nil
        }
        observingDuoId = nil
    }

    /// True while a match event for `activeDuoId` is still relevant (not signed out,
    /// not switched away, observer not stopped).
    private func isCurrent(activeDuoId: UUID, generation: Int) -> Bool {
        !Task.isCancelled && generation == sessionGeneration && observingDuoId == activeDuoId
    }

    private func handleMatchInsert(_ match: DuoMatchDTO, activeDuoId: UUID, generation: Int) async {
        guard match.duoA == activeDuoId || match.duoB == activeDuoId else { return }
        guard !shownMatchIds.contains(match.id) else { return }
        shownMatchIds.insert(match.id)
        matchesVersion += 1

        let otherId = (match.duoA == activeDuoId) ? match.duoB : match.duoA
        let myDuo = (try? await services.matchService.fetchDuo(id: activeDuoId)) ?? nil
        let otherDuo = (try? await services.matchService.fetchDuo(id: otherId)) ?? nil
        let myPhoto = await signedFirstPhoto(myDuo?.photos)
        let otherPhoto = await signedFirstPhoto(otherDuo?.photos)

        // Signed out / switched duo / observer stopped while we were fetching.
        guard isCurrent(activeDuoId: activeDuoId, generation: generation) else { return }
        matchBanner = MatchBannerData(
            matchId: match.id,
            myPhoto: myPhoto,
            otherPhoto: otherPhoto,
            otherBio: otherDuo?.bio ?? ""
        )
        // Fired by every participant's phone; dedupe on match_id in PostHog.
        Analytics.track(.matchCreated, ["match_id": match.id.uuidString])
    }

    /// Status / meetup changes (cancelled by block or leave, completed, spot pinned):
    /// refresh lists; drop a banner for a match that's no longer active.
    private func handleMatchUpdate(_ match: DuoMatchDTO, activeDuoId: UUID) {
        guard match.duoA == activeDuoId || match.duoB == activeDuoId else { return }
        matchesVersion += 1
        if match.status != "active", matchBanner?.matchId == match.id {
            matchBanner = nil
        }
    }

    /// Banner "Say hi": ask MainTabView to open this match's chat.
    func openChatFromBanner(_ matchId: UUID) {
        matchBanner = nil
        requestedChatMatchId = matchId
    }

    private func signedFirstPhoto(_ photos: [String]?) async -> URL? {
        guard let first = photos?.first else { return nil }
        if first.hasPrefix("http") { return URL(string: first) }
        return try? await services.duoPhotoService.signedURL(forPath: first)
    }

    // MARK: - Own app_user row (partner left / switched elsewhere)

    private func startAppUserObserver(userId: UUID) {
        guard appUserChannel == nil else { return }
        let channel = services.duoService.appUserChannel(userId: userId)
        appUserChannel = channel
        let stream = services.duoService.appUserUpdates(on: channel, userId: userId)
        appUserTask = Task { [weak self] in
            for await _ in stream {
                await self?.refreshDuos()
            }
        }
        Task { [weak self] in
            do {
                try await channel.subscribeWithError()
            } catch {
                print("❌ app_user Realtime subscribe failed: \(error)")
                guard let self, self.appUserChannel === channel else { return }
                self.stopAppUserObserver()   // next loadUserData retries
            }
        }
    }

    private func stopAppUserObserver() {
        appUserTask?.cancel()
        appUserTask = nil
        if let channel = appUserChannel {
            Task { await channel.unsubscribe() }
            appUserChannel = nil
        }
    }
}
