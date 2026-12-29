import SwiftUI

/// §9 weekly reset: "New week — same wing or switching it up?"
struct WeeklyResetSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let onSameWing: () -> Void
    let onSwitch: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            if let duo = appState.currentDuo {
                DuoPhotoThumb(photoRef: duo.photos.first, size: 80)
                Text(Copy.Duos.withPartner(duo.displayPartnerName))
                    .font(.headline)
            }
            Text(Copy.weeklyReset)
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            VStack(spacing: 12) {
                Button {
                    onSameWing()
                    dismiss()
                } label: {
                    Text(Copy.WeeklyReset.sameWing)
                        .font(.headline).frame(maxWidth: .infinity).padding()
                        .background(.uchicagoMaroon.gradient).foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                Button {
                    onSwitch()
                    dismiss()
                } label: {
                    Text(Copy.WeeklyReset.switchItUp)
                        .font(.headline).frame(maxWidth: .infinity).padding()
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.uchicagoMaroon)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .padding(24)
    }
}
