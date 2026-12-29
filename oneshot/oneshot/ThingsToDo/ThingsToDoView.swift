import SwiftUI
import CoreLocation
import Combine

// MARK: - View model

@MainActor
final class ThingsToDoViewModel: ObservableObject {
    @Published var places: [Place] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var selectedCategory: PlaceCategory = .coffee
    /// True when we searched around campus because location is off / unavailable.
    @Published var usingFallback = true

    private let placesService = PlacesService()

    /// Search the selected category around the user (or campus). Location stays on-device.
    func load(using location: LocationService) async {
        isLoading = places.isEmpty
        errorMessage = nil
        let origin: CLLocation
        if location.isAuthorized, let here = await location.currentLocation() {
            origin = here
            usingFallback = false
        } else {
            origin = LocationService.campus
            usingFallback = true
        }
        do {
            places = try await placesService.search(selectedCategory.query, near: origin)
        } catch {
            print("❌ Things To Do search error: \(error)")
            places = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - View

struct ThingsToDoView: View {
    @StateObject private var vm = ThingsToDoViewModel()
    @StateObject private var location = LocationService()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(PlaceCategory.allCases) { category in
                            CategoryPill(category: category,
                                         isSelected: vm.selectedCategory == category) {
                                vm.selectedCategory = category
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }

                content
            }
            .navigationTitle(Copy.ThingsToDo.title)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: vm.selectedCategory) { await vm.load(using: location) }
            .onChange(of: location.authorization) { _, _ in
                Task { await vm.load(using: location) }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: vm.usingFallback ? "building.columns.fill" : "location.fill")
                .foregroundColor(.uchicagoMaroon)
            Text(vm.usingFallback ? Copy.ThingsToDo.nearCampus : Copy.ThingsToDo.nearYou)
                .font(.subheadline.weight(.medium))
            Spacer()
            if !location.isAuthorized {
                Button(Copy.ThingsToDo.useMyLocation) { useMyLocation() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.uchicagoMaroon)
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private func useMyLocation() {
        if location.isDenied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        } else {
            Task {
                await location.requestPermissionIfNeeded()
                await vm.load(using: location)
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        ZStack {
            if vm.isLoading {
                ProgressView(Copy.ThingsToDo.loading)
            } else if let error = vm.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(Copy.ThingsToDo.errorTitle).font(.headline)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button(Copy.ThingsToDo.retry) {
                        Task { await vm.load(using: location) }
                    }
                }
            } else if vm.places.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text(Copy.ThingsToDo.empty)
                        .foregroundColor(.gray)
                }
            } else {
                List(vm.places) { place in
                    PlaceRow(place: place)
                }
                .listStyle(.plain)
                .refreshable { await vm.load(using: location) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Subviews

struct CategoryPill: View {
    let category: PlaceCategory
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: category.icon)
                Text(category.rawValue)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(isSelected ? category.color : Color(uiColor: .secondarySystemBackground))
            .foregroundColor(isSelected ? .white : .primary)
            .cornerRadius(20)
        }
        .buttonStyle(.plain)
    }
}

struct PlaceRow: View {
    let place: Place

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name)
                    .font(.headline)
                if !place.address.isEmpty {
                    Text(place.address)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                if let distance = place.distance {
                    Label(distance.friendlyDistance, systemImage: "figure.walk")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button {
                place.openInMaps()
            } label: {
                Label(Copy.ThingsToDo.maps, systemImage: "map")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundColor(.uchicagoMaroon)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    ThingsToDoView()
}
