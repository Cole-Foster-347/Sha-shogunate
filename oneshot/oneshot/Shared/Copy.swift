import Foundation

/// User-facing copy (CLAUDE.md §6: no hardcoded strings in views).
/// The `§9` block is canonical — use exactly. Everything below it is
/// placeholder copy for screens §9 doesn't cover; edit freely.
enum Copy {
    // MARK: §9 canonical
    static let tagline = "Meet as a pair. 45 minutes. Zero pressure."
    static let browseLine = "IRL > DMs"
    static let likeButton = "Like"
    static let pendingTray = "Your partner liked this duo — you in?"
    static let matchToast = "You matched — say hi?"
    static let checkInPrompt = "Check in: read your code 'PINE' to your match, then enter theirs within 10 minutes."
    static let gracePrompt = "Your match checked in. Running late? You have 5 more minutes."
    static let weeklyReset = "New week — same wing or switching it up?"
    static let leaveDuoConfirm = "Leaving ends this duo and its matches. Sure?"

    // MARK: Duos (placeholder)
    enum Duos {
        static let title = "Your Duos"
        static let active = "Active"
        static let makeActive = "Browse as this duo"
        static let browsingAs = "Browsing as"
        static let startAnother = "Start another duo"
        static let editDuo = "Edit Duo"
        static let editDuoSubtitle = "Bio, photos, and interests"
        static let leave = "Leave duo"
        static let leaveTitle = "Leave this duo?"
        static let leaveAction = "Leave"
        static let cancel = "Cancel"
        static let unnamedPartner = "Your partner"
        static func withPartner(_ name: String) -> String { "You + \(name)" }
        static let noBio = "No bio yet"
    }

    // MARK: Weekly reset (placeholder button labels; prompt is §9)
    enum WeeklyReset {
        static let sameWing = "Same wing"
        static let switchItUp = "Switch it up"
    }

    // MARK: Browse (placeholder)
    enum Browse {
        static let emptyTitle = "You're all caught up"
        static let emptySubtitle = "No more duos to show right now. Check back soon."
    }

    // MARK: Matches (placeholder)
    enum Matches {
        static let title = "Matches"
        static let emptyTitle = "No matches yet"
        static let emptySubtitle = "When two duos like each other, they'll show up here."
        static let openChat = "Tap to open the chat"
    }

    // MARK: Account (placeholder)
    enum Account {
        static let title = "Profile"
        static let nameSection = "Your name"
        static let namePlaceholder = "First name"
        static let save = "Save"
        static let saved = "Saved"
        static let emailSection = "Email"
        static let notifications = "Notifications"
        static let notificationsFooter = "Push notifications are coming soon."
        static let signOut = "Sign out"
        static let deleteAccount = "Delete account"
        static let deleteConfirm = "This permanently deletes your account, your duos, and their matches."
    }

    // MARK: Things To Do (placeholder)
    enum ThingsToDo {
        static let title = "Things to Do"
        static let nearYou = "Near you"
        static let nearCampus = "Near campus"
        static let useMyLocation = "Use my location"
        static let loading = "Finding spots nearby…"
        static let errorTitle = "Couldn't load spots"
        static let retry = "Retry"
        static let empty = "No spots found nearby"
        static let maps = "Maps"
    }
}

// MARK: - Auth / Browse actions (placeholder)
extension Copy {
    enum Auth {
        static let invalidEmail = "Please enter a valid email"
    }

    enum BrowseActions {
        static let loadErrorTitle = "Couldn't load duos"
        static let refresh = "Refresh"
        static let tryAgain = "Try again"
        static let reportTitle = "Report this duo"
        static let reportSentTitle = "Report sent"
        static let reportSentMessage = "Thanks — our team will take a look. Block this duo too if you'd like it hidden."
        static let ok = "OK"
        static let cancel = "Cancel"
    }
}
