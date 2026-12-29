import Foundation

/// Push notifications (CLAUDE.md §2, §7 step 10): STUBBED until the Apple
/// Developer account is enrolled. Call sites use this protocol so swapping in
/// an APNs implementation is a one-line change in `PushServiceProvider`.
///
/// APNs wiring checklist (later):
///  1. Enable the Push Notifications capability + APNs key in the dev portal.
///  2. `APNsPushService.requestAuthorization()` -> UNUserNotificationCenter,
///     then `UIApplication.shared.registerForRemoteNotifications()`.
///  3. Forward the device token from an app delegate to `register(deviceToken:)`
///     and store it in a `device_token` table (new migration, RLS: own rows).
///  4. Send from a Supabase Edge Function on match / chat / check-in inserts.
protocol PushService {
    /// Whether the user has granted permission (always false for the stub).
    var isAuthorized: Bool { get async }
    /// Ask for notification permission. Returns the granted state.
    func requestAuthorization() async -> Bool
    func register(deviceToken: Data) async
    func unregister() async
}

struct NoopPushService: PushService {
    var isAuthorized: Bool { get async { false } }
    func requestAuthorization() async -> Bool { false }
    func register(deviceToken: Data) async {}
    func unregister() async {}
}

enum PushServiceProvider {
    static var shared: PushService = NoopPushService()
}
