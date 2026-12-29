import Foundation

/// CLAUDE.md §10 — the ONLY events we fire. Raw values are the exact PostHog names.
enum AnalyticsEvent: String, CaseIterable {
    case onboardComplete = "onboard_complete"
    case duoCreated = "duo_created"
    case activeDuoSwitched = "active_duo_switched"
    case profileView = "profile_view"
    case likeIntentSent = "like_intent_sent"
    case duoLikeFormed = "duo_like_formed"
    case matchCreated = "match_created"
    case chatMessageSent = "chat_message_sent"
    case checkinOpened = "checkin_opened"
    case checkinSuccess = "checkin_success"
    case reportSent = "report_sent"
    case blockSet = "block_set"
}

/// Swap point for a real SDK. To wire PostHog: add the posthog-ios package,
/// write a `PostHogAnalyticsClient` conforming to this, and assign it to
/// `Analytics.client` at launch (key from Environment, never hardcoded).
protocol AnalyticsClient {
    func track(_ event: AnalyticsEvent, properties: [String: String])
    func identify(userId: UUID)
    func reset()
}

/// Default: logs in DEBUG, no-ops in release. No PII in properties — ids only.
struct ConsoleAnalyticsClient: AnalyticsClient {
    func track(_ event: AnalyticsEvent, properties: [String: String]) {
        #if DEBUG
        print("📊 \(event.rawValue) \(properties)")
        #endif
    }
    func identify(userId: UUID) {
        #if DEBUG
        print("📊 identify \(userId)")
        #endif
    }
    func reset() {
        #if DEBUG
        print("📊 reset")
        #endif
    }
}

enum Analytics {
    static var client: AnalyticsClient = ConsoleAnalyticsClient()

    static func track(_ event: AnalyticsEvent, _ properties: [String: String] = [:]) {
        client.track(event, properties: properties)
    }
    static func identify(_ userId: UUID) { client.identify(userId: userId) }
    static func reset() { client.reset() }
}
