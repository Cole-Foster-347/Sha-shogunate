import Foundation

/// Placeholder copy for the chat screen + its report/block flow (not in §9).
extension Copy {
    enum Chat {
        static let title = "Chat"
        static let messagePlaceholder = "Message"
        static let report = "Report"
        static let block = "Block"
        static let cancel = "Cancel"
        static let ok = "OK"

        static let blockTitle = "Block this duo?"
        static let blockMessage = "This also ends your match and closes this chat."
        static let blockConfirmTitle = "Are you sure?"
        static let blockConfirmMessage = "Blocking is permanent — you won't be able to match or chat with this duo again."

        static let reportTitle = "Report this duo"
        static let reportSentTitle = "Report sent"
        static let reportSentMessage = "Thanks — our team will take a look. Block this duo too if you'd like to end the match."
    }
}
