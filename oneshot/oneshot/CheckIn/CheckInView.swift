import SwiftUI
import Combine
import Supabase
import Realtime
import CoreLocation

// MARK: - View model

/// Drives one match's check-in: open it, show MY duo's code, count down the
/// soft window, take THEIR code, and track who has arrived (CLAUDE.md §7 step 8).
/// Two codes, so each duo can only check in by hearing the other's in person.
@MainActor
final class CheckInViewModel: ObservableObject {
    @Published var checkIn: CheckInDTO?
    /// My duo's code — the one I read out. Never the other duo's (RLS, 0009).
    @Published var myCode: String?
    @Published var draft = ""
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var errorMessage: String?

    /// Ticks once a second so the countdown re-renders.
    @Published var now = Date()

    // Location sanity check (on-device only — the phone's position is never sent or stored).
    /// The match's pinned venue, if any (0012).
    @Published var meetupSpot: MeetupSpot?
    /// My distance from the venue, computed locally. nil = unknown (no spot / location off).
    @Published var distanceToSpot: CLLocationDistance?
    @Published var locationUnavailable = false
    /// Shown when "I'm here" is tapped far from the spot. Soft: you can check in anyway.
    @Published var showFarWarning = false
    /// Beyond this, warn before checking in. Generous: indoor GPS drifts.
    let farThreshold: CLLocationDistance = 400
    private let location = LocationService()

    private let matchId: UUID
    private let service: CheckInService?
    private var myDuoId: UUID?
    private var otherDuoId: UUID?
    private var channel: RealtimeChannelV2?
    private var listenTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    /// Set by stop(); start() checks it after each await so a sheet dismissed
    /// mid-load doesn't go on to open a channel nobody will close.
    private var stopped = false

    /// Grace granted once your match is here and you aren't (§9 grace copy).
    private let graceSecs: TimeInterval = 300

    /// Live init.
    init(matchId: UUID, service: CheckInService) {
        self.matchId = matchId
        self.service = service
    }

    /// Sample init for previews (no network) — mirrors PendingLikesViewModel.
    init(sample: CheckInDTO, myCode: String, mine: UUID, other: UUID) {
        self.matchId = sample.matchId
        self.service = nil
        self.checkIn = sample
        self.myCode = myCode
        self.myDuoId = mine
        self.otherDuoId = other
    }

    // MARK: Derived state

    var iHaveArrived: Bool {
        guard let checkIn, let mine = myDuoId else { return false }
        return checkIn.hasArrived(mine)
    }

    var matchHasArrived: Bool {
        guard let checkIn, let other = otherDuoId else { return false }
        return checkIn.hasArrived(other)
    }

    var isComplete: Bool { checkIn?.isComplete == true }

    /// True once your match is here and you still aren't — the grace case.
    var isInGrace: Bool { matchHasArrived && !iHaveArrived }

    /// End of the window, plus grace if it applies. The window is SOFT: past it
    /// you can still check in, the countdown just stops.
    var deadline: Date? {
        guard let ends = checkIn?.windowEnds else { return nil }
        return isInGrace ? ends.addingTimeInterval(graceSecs) : ends
    }

    var secondsLeft: Int {
        guard let deadline else { return 0 }
        return max(0, Int(deadline.timeIntervalSince(now).rounded(.down)))
    }

    var windowPassed: Bool {
        guard deadline != nil else { return false }
        return secondsLeft == 0
    }

    /// "9:58"
    var countdownText: String {
        let s = secondsLeft
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Adapts §9 ("Check in: enter your code 'PINE' within 10 minutes.") to two
    /// codes: you read yours out and enter theirs. Uses the row's own window_secs.
    var prompt: String {
        guard let checkIn else { return "" }
        let minutes = max(1, checkIn.windowSecs / 60)
        let mine = myCode.map { " '\($0)'" } ?? ""
        return "Check in: read your code\(mine) to your match, then enter theirs within \(minutes) minutes."
    }

    /// §9 grace copy, shown verbatim once your match is here.
    var gracePrompt: String {
        "Your match checked in. Running late? You have 5 more minutes."
    }

    var canSubmit: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting && !iHaveArrived
    }

    // MARK: Lifecycle

    /// Resolve the two duos, open (or join) the check-in, then subscribe (§8).
    func start() async {
        guard let service else {        // sample VM keeps injected data
            startTicking()
            return
        }
        stopped = false
        isLoading = true
        errorMessage = nil
        do {
            let duos = try await service.duoIds(inMatch: matchId)
            myDuoId = duos.mine
            otherDuoId = duos.other
            meetupSpot = try? await ServiceContainer.shared.matchService.fetchMeetupSpot(matchId: matchId)
            let row = try await service.open(matchId: matchId)
            checkIn = row
            if !row.isComplete {
                myCode = try await service.myCode(checkInId: row.id)
            }
        } catch {
            print("❌ Check-in open error: \(error)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
        guard !stopped else { return }

        startTicking()
        if meetupSpot != nil { Task { await refreshDistance() } }

        let ch = service.channel(matchId: matchId)
        channel = ch
        // Register the postgres-change listeners BEFORE subscribing.
        let stream = service.checkInChanges(on: ch, matchId: matchId)
        listenTask = Task { [weak self] in
            for await row in stream {
                guard let self else { continue }
                // Only this match's current check-in; ignore stale rows.
                if self.checkIn == nil || row.id == self.checkIn?.id {
                    self.checkIn = row
                }
            }
        }
        do {
            try await ch.subscribeWithError()
        } catch {
            print("❌ Check-in channel subscribe failed: \(error)")
            errorMessage = error.localizedDescription
        }
        // Dismissed while subscribing: stop() saw no channel yet, so close it here.
        if stopped {
            await ch.unsubscribe()
            channel = nil
        }
    }

    /// Recompute my distance from the pinned venue (on-device).
    func refreshDistance() async {
        guard let spotLoc = meetupSpot?.location else { return }
        if let here = await location.currentLocation() {
            distanceToSpot = here.distance(from: spotLoc)
            locationUnavailable = false
        } else {
            distanceToSpot = nil
            locationUnavailable = true
        }
    }

    var spotName: String { meetupSpot?.name ?? "" }
    var isFarFromSpot: Bool { (distanceToSpot ?? 0) > farThreshold }

    /// Enter the code and mark my duo arrived. If a spot is pinned and the phone
    /// says I'm far from it, ask first (soft — `force` skips the check).
    func submit(force: Bool = false) async {
        let code = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, let service else { return }
        if !force, meetupSpot != nil {
            await refreshDistance()
            if isFarFromSpot {
                showFarWarning = true
                return
            }
        }
        isSubmitting = true
        errorMessage = nil
        do {
            checkIn = try await service.arrive(matchId: matchId, code: code)
            draft = ""
        } catch {
            print("❌ Check-in arrive error: \(error)")
            errorMessage = error.localizedDescription
        }
        isSubmitting = false
    }

    /// Unsubscribe on view disappear (§8).
    func stop() async {
        stopped = true
        tickTask?.cancel()
        tickTask = nil
        listenTask?.cancel()
        listenTask = nil
        if let channel {
            await channel.unsubscribe()
            self.channel = nil
        }
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.now = Date()
            }
        }
    }
}

// MARK: - View

struct CheckInView: View {
    @StateObject private var vm: CheckInViewModel
    @Environment(\.dismiss) private var dismiss

    init(matchId: UUID) {
        _vm = StateObject(wrappedValue: CheckInViewModel(
            matchId: matchId,
            service: ServiceContainer.shared.checkInService
        ))
    }

    /// Sample init for previews (no network) — mirrors BrowseView.
    init(viewModel: CheckInViewModel) {
        _vm = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading {
                    ProgressView()
                } else if vm.checkIn == nil {
                    BrowseMessageView(systemImage: "exclamationmark.circle",
                                      title: "Couldn't open check-in",
                                      subtitle: vm.errorMessage ?? "Try again in a moment.")
                } else {
                    content
                }
            }
            .navigationTitle("Check in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await vm.start() }
        .onDisappear { Task { await vm.stop() } }
        .alert(Copy.Meetup.farTitle, isPresented: $vm.showFarWarning) {
            Button(Copy.Meetup.notYet, role: .cancel) {}
            Button(Copy.Meetup.checkInAnyway) { Task { await vm.submit(force: true) } }
        } message: {
            Text(Copy.Meetup.farMessage((vm.distanceToSpot ?? 0).friendlyDistance, vm.spotName))
        }
    }

    /// "📍 Meet at X · You're about 120 m away" — only when a spot is pinned.
    @ViewBuilder private var spotStatus: some View {
        if vm.meetupSpot != nil {
            VStack(spacing: 2) {
                Label("\(Copy.Meetup.meetAt) \(vm.spotName)", systemImage: "mappin.and.ellipse")
                    .font(.subheadline.weight(.semibold))
                if let d = vm.distanceToSpot {
                    Text(Copy.Meetup.distanceAway(d.friendlyDistance))
                        .font(.caption)
                        .foregroundStyle(vm.isFarFromSpot ? .orange : .secondary)
                } else if vm.locationUnavailable {
                    Text(Copy.Meetup.locationUnknown).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 24) {
                if !vm.isComplete {
                    codeCard
                }

                if vm.isComplete {
                    completeBanner
                } else {
                    Text(vm.prompt)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)

                    if vm.isInGrace {
                        graceBanner
                    }

                    countdown
                    spotStatus
                    entryField
                }

                arrivalRows

                if let error = vm.errorMessage, vm.checkIn != nil {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }
            .padding(.vertical, 24)
        }
    }

    /// The shared word, big enough to read aloud across a table.
    private var codeCard: some View {
        VStack(spacing: 8) {
            Text("YOUR CODE — READ IT TO THEM")
                .font(.caption).fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .tracking(1.5)
            Text(vm.myCode ?? "")
                .font(.system(size: 46, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 36).padding(.vertical, 18)
                .background(Color.roomeetGradient)
                .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    private var countdown: some View {
        Group {
            if vm.windowPassed {
                // Soft window (§7 step 8) — late is still fine.
                Label("Window passed — you can still check in",
                      systemImage: "clock.arrow.circlepath")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Label("\(vm.countdownText) left", systemImage: "clock")
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.uchicagoMaroon)
            }
        }
    }

    private var graceBanner: some View {
        Text(vm.gracePrompt)
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color.uchicagoMaroon.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
    }

    private var completeBanner: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(.uchicagoMaroon.gradient)
            Text("You're both here.").font(.headline)
            Text("45 minutes. Zero pressure.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var entryField: some View {
        VStack(spacing: 12) {
            TextField("Their code", text: $vm.draft)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .multilineTextAlignment(.center)
                .font(.title3.weight(.semibold))
                .disabled(vm.iHaveArrived)
                .padding(.horizontal)

            Button {
                Task { await vm.submit() }
            } label: {
                HStack {
                    if vm.isSubmitting { ProgressView().tint(.white) }
                    Text(vm.iHaveArrived ? "You're checked in" : "I'm here")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(vm.canSubmit ? AnyShapeStyle(Color.roomeetGradient)
                                         : AnyShapeStyle(Color(.systemGray4)))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(!vm.canSubmit)
            .padding(.horizontal)
        }
    }

    private var arrivalRows: some View {
        VStack(spacing: 10) {
            arrivalRow(label: "You", arrived: vm.iHaveArrived)
            arrivalRow(label: "Your match", arrived: vm.matchHasArrived)
        }
        .padding(.horizontal, 24)
    }

    private func arrivalRow(label: String, arrived: Bool) -> some View {
        HStack {
            Image(systemName: arrived ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(arrived ? AnyShapeStyle(Color.uchicagoMaroon)
                                         : AnyShapeStyle(Color.secondary))
            Text(label)
            Spacer()
            Text(arrived ? "Here" : "Not yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Previews

private func sampleCheckIn(arrived: [String: Bool], status: String = "open") -> CheckInDTO {
    let opened = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-42))
    return CheckInDTO(
        id: UUID(),
        matchId: UUID(),
        code: nil,
        openedAt: opened,
        windowSecs: 600,
        arrived: arrived,
        status: status
    )
}

#Preview("Waiting") {
    let mine = UUID(), other = UUID()
    return CheckInView(viewModel: CheckInViewModel(
        sample: sampleCheckIn(arrived: [:]), myCode: "PINE", mine: mine, other: other
    ))
}

#Preview("Grace — match is here") {
    let mine = UUID(), other = UUID()
    return CheckInView(viewModel: CheckInViewModel(
        sample: sampleCheckIn(arrived: [other.uuidString.lowercased(): true]),
        myCode: "PINE", mine: mine, other: other
    ))
}
