import Foundation

/// Placeholder copy for the app shell: loading/error states, live-update failures,
/// and chat states (not in §9).
extension Copy {
    enum AppShell {
        static let retry = "Retry"
        static let done = "Done"

        static let duosLoadFailedTitle = "Couldn't load your duos"
        static let duosLoadFailedSubtitle = "Check your connection and try again."

        static let matchesLoadFailedTitle = "Couldn't load matches"
        static let matchesLoadFailedSubtitle = "Check your connection and try again."

        static let chatLiveUpdatesFailed = "Live chat isn't connecting — new messages may not appear until you reopen the chat."
        static let matchEnded = "This match has ended — the chat is closed."
        static let blockFailed = "Couldn't block this duo. Please try again."
        static let reportFailed = "Couldn't send your report. Please try again."
    }
}
