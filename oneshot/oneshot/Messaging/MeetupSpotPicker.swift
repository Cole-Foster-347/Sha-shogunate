import SwiftUI
import CoreLocation
import MapKit
import Combine

/// Pick a public venue for a match (Apple Maps search near you, or near campus
/// if location is off). Your location is only used on-device to rank results.
@MainActor
final class MeetupSpotPickerModel: ObservableObject {
    @Published var query = ""
    @Published var results: [Place] = []
    @Published var isLoading = false
    @Published var usingFallback = false

    let location = LocationService()
    private let places = PlacesService()

    func search(_ text: String? = nil) async {
        let q = (text ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        isLoading = true
        defer { isLoading = false }
        let here = await location.currentLocation()
        usingFallback = here == nil
        do {
            results = try await places.search(q.isEmpty ? "coffee" : q, near: here ?? LocationService.campus)
        } catch {
            print("⚠️ Spot search error: \(error)")
            results = []
        }
    }
}

struct MeetupSpotPicker: View {
    let onPick: (Place) -> Void
    @StateObject private var model = MeetupSpotPickerModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(PlaceCategory.allCases) { category in
                                CategoryPill(category: category, isSelected: false) {
                                    model.query = ""
                                    Task { await model.search(category.query) }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                } header: {
                    Text(model.usingFallback ? Copy.Meetup.nearCampus : Copy.Meetup.nearYou)
                }

                if model.isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if model.results.isEmpty {
                    Text(Copy.Meetup.noResults).foregroundStyle(.secondary)
                } else {
                    ForEach(model.results) { place in
                        Button {
                            onPick(place)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name).font(.headline).foregroundStyle(.primary)
                                    if !place.address.isEmpty {
                                        Text(place.address).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let d = place.distance {
                                    Text(d.friendlyDistance).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(Copy.Meetup.pickerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $model.query, prompt: Copy.Meetup.searchPrompt)
            .onSubmit(of: .search) { Task { await model.search() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Copy.Meetup.cancel) { dismiss() }
                }
            }
            .task { await model.search() }
        }
    }
}

/// Banner pinned to the top of a match chat: the venue, or a prompt to pick one.
struct MeetupSpotBanner: View {
    let spot: MeetupSpot?
    let onPick: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "mappin.circle.fill")
                .font(.title2)
                .foregroundStyle(.uchicagoMaroon.gradient)
            VStack(alignment: .leading, spacing: 2) {
                if let spot, let name = spot.name {
                    Text("\(Copy.Meetup.meetAt) \(name)").font(.subheadline.weight(.semibold))
                    if let address = spot.address, !address.isEmpty {
                        Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text(Copy.Meetup.pickSpot).font(.subheadline.weight(.semibold))
                    Text(Copy.Meetup.pickSpotSubtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let spot, let loc = spot.location {
                Button {
                    let item = MKMapItem(location: loc, address: nil)
                    item.name = spot.name
                    item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                } label: {
                    Image(systemName: "arrow.triangle.turn.up.right.circle.fill").font(.title2)
                }
                .accessibilityLabel(Copy.Meetup.directions)
            }
            if spot != nil {
                Button(Copy.Meetup.change, action: onPick)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.uchicagoMaroon)
            } else {
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
        .contentShape(Rectangle())
        .onTapGesture { if spot == nil { onPick() } }
    }
}
