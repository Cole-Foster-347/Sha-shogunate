import SwiftUI

/// Small circular thumbnail of a duo's first photo. Storage paths resolve to signed,
/// expiring URLs (§4.7); legacy `http` seed entries are used as-is.
struct DuoPhotoThumb: View {
    let photoRef: String?
    var size: CGFloat = 52

    @State private var url: URL?

    var body: some View {
        ZStack {
            Circle().fill(Color.uchicagoMaroon.opacity(0.15))
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    icon
                }
            } else {
                icon
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: photoRef) {
            guard let ref = photoRef else { url = nil; return }
            if ref.hasPrefix("http") {
                url = URL(string: ref)
            } else {
                url = try? await ServiceContainer.shared.duoPhotoService.signedURL(forPath: ref)
            }
        }
    }

    private var icon: some View {
        Image(systemName: "person.2.fill")
            .font(.system(size: size * 0.38))
            .foregroundStyle(.uchicagoMaroon.gradient)
    }
}
