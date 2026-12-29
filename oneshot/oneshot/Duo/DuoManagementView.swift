import SwiftUI

/// Duos tab: every duo I'm in, which one is active (the identity I browse as),
/// switch / edit / preview / leave, and start another duo (§2 multiple duos).
struct DuoManagementView: View {
    @EnvironmentObject var appState: AppState
    @State private var showNewDuo = false
    @State private var leaving: MyDuo?

    var body: some View {
        NavigationStack {
            List {
                if let active = appState.currentDuo {
                    Section(Copy.Duos.browsingAs) {
                        DuoRow(duo: active, isActive: true)
                        NavigationLink {
                            EditDuoView(duoId: active.id, initialBio: active.bio ?? "")
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Copy.Duos.editDuo)
                                    Text(Copy.Duos.editDuoSubtitle)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "pencil").foregroundColor(.uchicagoMaroon)
                            }
                        }
                        NavigationLink {
                            DuoPreviewView(duo: active)
                        } label: {
                            Label(Copy.Duos.previewCard, systemImage: "eye")
                        }
                        Button(role: .destructive) { leaving = active } label: {
                            Label(Copy.Duos.leave, systemImage: "person.badge.minus")
                        }
                    }
                }

                let others = appState.myDuos.filter { $0.id != appState.currentDuo?.id }
                if !others.isEmpty {
                    Section(Copy.Duos.title) {
                        ForEach(others) { duo in
                            Button {
                                Task { await appState.switchActiveDuo(to: duo) }
                            } label: {
                                DuoRow(duo: duo, isActive: false)
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button(Copy.Duos.leaveAction, role: .destructive) { leaving = duo }
                            }
                            .contextMenu {
                                Button { Task { await appState.switchActiveDuo(to: duo) } } label: {
                                    Label(Copy.Duos.makeActive, systemImage: "checkmark.circle")
                                }
                                Button(role: .destructive) { leaving = duo } label: {
                                    Label(Copy.Duos.leave, systemImage: "person.badge.minus")
                                }
                            }
                        }
                    }
                }

                Section {
                    Button { showNewDuo = true } label: {
                        Label(Copy.Duos.startAnother, systemImage: "plus.circle.fill")
                            .foregroundColor(.uchicagoMaroon)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Copy.Duos.title)
            .refreshable { await appState.refreshDuos() }
            .overlay { if appState.isLoading { ProgressView() } }
            .sheet(isPresented: $showNewDuo) {
                NavigationStack {
                    DuoSetupFlowView(onDone: { showNewDuo = false })
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(Copy.Duos.cancel) { showNewDuo = false }
                            }
                        }
                }
            }
            .alert(Copy.Duos.leaveTitle, isPresented: Binding(
                get: { leaving != nil },
                set: { if !$0 { leaving = nil } }
            ), presenting: leaving) { duo in
                Button(Copy.Duos.cancel, role: .cancel) {}
                Button(Copy.Duos.leaveAction, role: .destructive) {
                    Task { await appState.leaveDuo(duo) }
                }
            } message: { _ in
                Text(Copy.leaveDuoConfirm)
            }
        }
    }
}

// MARK: - Row

struct DuoRow: View {
    let duo: MyDuo
    let isActive: Bool

    var body: some View {
        HStack(spacing: 14) {
            DuoPhotoThumb(photoRef: duo.photos.first)
            VStack(alignment: .leading, spacing: 3) {
                Text(Copy.Duos.withPartner(duo.displayPartnerName))
                    .font(.headline)
                Text((duo.bio?.isEmpty == false ? duo.bio : nil) ?? Copy.Duos.noBio)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if isActive {
                Text(Copy.Duos.active)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.uchicagoMaroon, in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: - Preview (how other duos see you in Browse)

struct DuoPreviewView: View {
    let duo: MyDuo

    var body: some View {
        BrowseDuoCard(duo: DuoProfileDTO(
            id: duo.id, memberA: duo.memberA, memberB: duo.memberB,
            photos: duo.photos, bio: duo.bio, activeWeek: duo.activeWeek,
            reliabilityScore: 0, status: duo.status, createdAt: duo.createdAt
        ))
        .padding()
        .navigationTitle(Copy.Duos.previewTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Active-duo switcher (Browse toolbar)

/// Compact menu to change which duo you browse as, without leaving Browse.
struct ActiveDuoSwitcher: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        Menu {
            Section(Copy.Duos.browsingAs) {
                ForEach(appState.myDuos) { duo in
                    Button {
                        Task { await appState.switchActiveDuo(to: duo) }
                    } label: {
                        if duo.id == appState.currentDuo?.id {
                            Label(Copy.Duos.withPartner(duo.displayPartnerName), systemImage: "checkmark")
                        } else {
                            Text(Copy.Duos.withPartner(duo.displayPartnerName))
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                DuoPhotoThumb(photoRef: appState.currentDuo?.photos.first, size: 28)
                if appState.myDuos.count > 1 {
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
            }
            .foregroundColor(.uchicagoMaroon)
        }
        .accessibilityLabel(Copy.Duos.browsingAs)
    }
}
