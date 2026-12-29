import Foundation
import SwiftUI
import MapKit
import Combine

// MARK: - Models

/// A venue from Apple Maps search. Distance is computed on-device from the
/// phone's location (or campus fallback) and never leaves the phone.
struct Place: Identifiable, Hashable {
    let id: String
    let name: String
    let address: String
    let coordinate: CLLocationCoordinate2D
    let distance: CLLocationDistance?
    let mapItem: MKMapItem

    static func == (l: Place, r: Place) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    func openInMaps() {
        mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

enum PlaceCategory: String, CaseIterable, Identifiable {
    case coffee = "Coffee"
    case cheapEats = "Cheap Eats"
    case dessert = "Dessert"
    case bars = "Bars"
    case activities = "Activities"

    var id: String { rawValue }

    var query: String {
        switch self {
        case .coffee: return "coffee"
        case .cheapEats: return "cheap eats"
        case .dessert: return "dessert"
        case .bars: return "bar"
        case .activities: return "bowling arcade museum"
        }
    }

    var icon: String {
        switch self {
        case .coffee: return "cup.and.saucer.fill"
        case .cheapEats: return "takeoutbag.and.cup.and.straw.fill"
        case .dessert: return "birthday.cake.fill"
        case .bars: return "wineglass.fill"
        case .activities: return "figure.bowling"
        }
    }

    var color: Color {
        switch self {
        case .coffee: return .brown
        case .cheapEats: return .orange
        case .dessert: return .pink
        case .bars: return .blue
        case .activities: return .green
        }
    }
}

// MARK: - Service

/// Apple Maps (MKLocalSearch) — free, no API key, works in the Simulator.
@MainActor
final class PlacesService {
    /// Search radius around the user (≈ walkable / short ride from campus).
    private let radius: CLLocationDistance = 3_000

    /// Venues matching `query` near `origin`, nearest first.
    func search(_ query: String, near origin: CLLocation) async throws -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: origin.coordinate,
                                            latitudinalMeters: radius * 2,
                                            longitudinalMeters: radius * 2)
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item -> Place? in
            let coord = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(coord) else { return nil }
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            let name = item.name ?? "Unnamed spot"
            return Place(
                id: "\(name)|\(coord.latitude)|\(coord.longitude)",
                name: name,
                address: Self.shortAddress(item.placemark),
                coordinate: coord,
                distance: loc.distance(from: origin),
                mapItem: item
            )
        }
        .sorted { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
    }

    private static func shortAddress(_ p: MKPlacemark) -> String {
        [[p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " "), p.locality]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}
