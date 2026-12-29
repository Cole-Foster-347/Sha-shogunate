import Foundation

/// Placeholder copy for the tab bar, splash, browse, pending likes, duo setup/edit,
/// and the match banner (not in §9 unless noted).
extension Copy {
    enum Tabs {
        static let browse = "Browse"
        static let matches = "Matches"
        static let duos = "Duos"
        static let thingsToDo = "To Do"
        static let profile = "Profile"
    }

    enum Splash {
        static let tagLead = "Meet as a pair."
    }

    enum Pending {
        static let title = "Pending"
        static let done = "Done"
        static let skip = "Skip"
        static let confirm = "Confirm"
        static let emptyTitle = "Nothing to confirm"
        static let emptySubtitle = "When your partner likes a duo, it'll show up here for you to confirm."
    }

    enum DuoSetup {
        static let title = "Find Your Duo"
        static let create = "Create a duo"
        static let join = "Join with a code"
        static let shareCode = "Share this code with your duo partner"
        static let shareCodeHint = "They enter it on their phone to form your duo. Tap Continue once they've accepted."
        static let continueAction = "Continue"
        static let back = "Back"
        static let enterCode = "Enter your partner's code"
        static let codePlaceholder = "PINE-4823"
        static let joinAction = "Join duo"
    }

    enum EditDuo {
        static let title = "Edit Duo"
        static let errorTitle = "Something went wrong"
        static let ok = "OK"
        static let bioTitle = "Duo Bio"
        static let bioPlaceholder = "Tell other duos who you two are…"
        static let saveBio = "Save Bio"
        static let photosTitle = "Duo Photos"
        static func maxPhotos(_ n: Int) -> String { "You've added the max of \(n) photos." }
        static let interestsTitle = "Interests"
        static let noInterests = "No interests available yet."
        static let interestsHint = "Tap to add or remove. Picked tags show your duo's vibe."
    }

    enum MatchBanner {
        static let sayHi = "Say hi"
    }
}

extension Copy.Browse {
    static let title = "Browse"
    static let report = "Report"
}

extension Copy.Duos {
    static let previewCard = "Preview your card"
    static let previewTitle = "Preview"
}

extension Copy.AppShell {
    static let waitingForPartner = "Waiting for your friend to accept the code…"
    static let needDuoToAddPhotos = "You need an active duo to add photos."
    static let needDuoToRemovePhotos = "You need an active duo to remove photos."
}
