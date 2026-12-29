import SwiftUI

/// Create-or-join a duo via invite code. Used for the first duo (RootView) and
/// for starting another duo from the Duos tab (multiple duos allowed, §2).
struct DuoSetupFlowView: View {
    @EnvironmentObject var appState: AppState
    /// Set when presented as a sheet (starting an additional duo).
    var onDone: (() -> Void)? = nil

    enum Mode { case choose, create, join }
    @State private var mode: Mode = .choose
    @State private var enteredCode: String = ""

    var body: some View {
        Group {
            switch mode {
            case .choose: chooseView
            case .create: createView
            case .join:   joinView
            }
        }
        .animation(.easeInOut, value: mode)
        .onChange(of: appState.currentDuo?.id) { _ in
            if appState.activeInviteCode == nil, appState.errorMessage == nil { onDone?() }
        }
        .onDisappear { appState.cancelInviteFlow() }
    }

    // MARK: A or B chooser

    private var chooseView: some View {
        VStack(spacing: 32) {
            VStack(spacing: 16) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.uchicagoMaroon.gradient)
                Text(Copy.DuoSetup.title)
                    .font(.largeTitle.bold())
                Text(Copy.tagline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)

            Spacer()

            VStack(spacing: 12) {
                Button {
                    Task {
                        await appState.createInvite()
                        if appState.activeInviteCode != nil { mode = .create }
                    }
                } label: {
                    Label(Copy.DuoSetup.create, systemImage: "plus.circle.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding()
                        .background(.uchicagoMaroon.gradient).foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }

                Button { mode = .join } label: {
                    Label(Copy.DuoSetup.join, systemImage: "arrow.right.circle.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding()
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.uchicagoMaroon)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    // MARK: Creator (A) — show code, wait for accept

    private var createView: some View {
        VStack(spacing: 28) {
            Spacer()
            Text(Copy.DuoSetup.shareCode)
                .font(.headline).multilineTextAlignment(.center)

            Text(appState.activeInviteCode ?? "…")
                .font(.system(size: 44, weight: .bold, design: .monospaced))
                .padding(.vertical, 24).padding(.horizontal, 32)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))

            Text(Copy.DuoSetup.shareCodeHint)
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.secondary).padding(.horizontal, 32)

            if let msg = appState.errorMessage {
                Text(msg).font(.footnote).foregroundColor(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 32)
            }

            Spacer()

            Button {
                Task { await appState.confirmInviteAccepted() }
            } label: {
                Group {
                    if appState.isLoading { ProgressView().tint(.white) }
                    else { Text(Copy.DuoSetup.continueAction) }
                }
                .font(.headline).frame(maxWidth: .infinity).padding()
                .background(.uchicagoMaroon.gradient).foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .disabled(appState.isLoading)
            .padding(.horizontal, 24)

            Button { mode = .choose; appState.cancelInviteFlow() } label: {
                Text(Copy.DuoSetup.back).font(.subheadline).foregroundColor(.secondary)
            }
            .padding(.bottom, 24)
        }
    }

    // MARK: Accepter (B) — enter code

    private var joinView: some View {
        VStack(spacing: 28) {
            Spacer()
            Text(Copy.DuoSetup.enterCode)
                .font(.headline)

            TextField(Copy.DuoSetup.codePlaceholder, text: $enteredCode)
                .font(.system(.title2, design: .monospaced))
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding()
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 32)

            if let msg = appState.errorMessage {
                Text(msg).font(.footnote).foregroundColor(.uchicagoMaroon)
                    .multilineTextAlignment(.center).padding(.horizontal, 32)
            }

            Spacer()

            VStack(spacing: 12) {
                Button {
                    Task { await appState.acceptInvite(code: enteredCode) }
                } label: {
                    Group {
                        if appState.isLoading { ProgressView().tint(.white) }
                        else { Text(Copy.DuoSetup.joinAction) }
                    }
                    .font(.headline).frame(maxWidth: .infinity).padding()
                    .background(.uchicagoMaroon.gradient).foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .disabled(appState.isLoading || enteredCode.trimmingCharacters(in: .whitespaces).isEmpty)

                Button { mode = .choose; appState.errorMessage = nil } label: {
                    Text(Copy.DuoSetup.back).font(.subheadline).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
    }
}

