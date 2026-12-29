import Foundation

/// Placeholder copy for the meetup spot + check-in location check (not in §9).
extension Copy {
    enum Meetup {
        static let pickSpot = "Pick a meetup spot"
        static let pickSpotSubtitle = "So you both know where — and check-in can confirm you made it."
        static let meetAt = "Meet at"
        static let change = "Change"
        static let directions = "Directions"
        static let pickerTitle = "Meetup spot"
        static let searchPrompt = "Search cafés, bars, places…"
        static let nearYou = "Near you"
        static let nearCampus = "Near campus"
        static let noResults = "No spots found"
        static let cancel = "Cancel"

        static func distanceAway(_ d: String) -> String { "You're about \(d) away" }
        static let locationUnknown = "Location off — we can't confirm you're there"
        static let farTitle = "Not at the spot?"
        static func farMessage(_ d: String, _ spot: String) -> String {
            "Your phone puts you about \(d) from \(spot). Check in anyway?"
        }
        static let checkInAnyway = "Check in anyway"
        static let notYet = "Not yet"
    }
}
