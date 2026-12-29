import Foundation
import Supabase
import Realtime

/// Duo lifecycle against the canonical backend (0011_duo_lifecycle.sql):
/// list my duos, switch the active duo, leave a duo, weekly reset, account
/// deletion, and a Realtime feed of my own app_user row.
@MainActor
final class DuoService {
    private let supabase = SupabaseConfig.shared.client
    private let authService: AuthService
    private let duoPhotoService: DuoPhotoService

    init(authService: AuthService, duoPhotoService: DuoPhotoService) {
        self.authService = authService
        self.duoPhotoService = duoPhotoService
    }

    // MARK: - Reads

    /// All my ACTIVE duos with partner name (security-definer RPC — app_user is self-read only).
    func myDuos() async throws -> [MyDuo] {
        try await supabase.rpc("my_duos").execute().value
    }

    func myName() async throws -> String? {
        let me = try authService.getCurrentUserId()
        struct Row: Decodable { let name: String? }
        let rows: [Row] = try await supabase
            .from("app_user").select("name")
            .eq("id", value: me.uuidString)
            .execute().value
        return rows.first?.name
    }

    // MARK: - Writes

    /// Switch which duo I browse / like / match as (§2, §4.4). Membership-checked server-side.
    func setActiveDuo(_ duoId: UUID) async throws {
        try await supabase
            .rpc("set_active_duo", params: ["p_duo_id": duoId.uuidString])
            .execute()
    }

    /// Leave (end) a duo: remove its Storage photos while I'm still a member,
    /// then `leave_duo` cancels matches, deletes the duo and re-points both
    /// members' active duo. Photo cleanup failures don't block leaving.
    func leaveDuo(_ duo: MyDuo) async throws {
        var photos = duo.photos
        for path in duo.photos where !path.hasPrefix("http") {
            do {
                photos = try await duoPhotoService.removePhoto(path, fromDuo: duo.id, existingPhotos: photos)
            } catch {
                print("⚠️ Leave: couldn't remove photo \(path): \(error)")
            }
        }
        try await supabase
            .rpc("leave_duo", params: ["p_duo_id": duo.id.uuidString])
            .execute()
    }

    /// "Same wing" on the weekly reset prompt: stamp this ISO week on the duo.
    func confirmWeek(duoId: UUID, week: Int = WeekKey.current) async throws {
        try await supabase
            .from("duo_profile")
            .update(["active_week": week])
            .eq("id", value: duoId.uuidString)
            .execute()
    }

    func updateMyName(_ name: String) async throws {
        let me = try authService.getCurrentUserId()
        try await supabase
            .from("app_user")
            .update(["name": name])
            .eq("id", value: me.uuidString)
            .execute()
    }

    /// Leave every duo (so partners fall back cleanly + photos are removed), then
    /// delete the auth user server-side. Caller signs out afterwards.
    func deleteMyAccount() async throws {
        for duo in try await myDuos() {
            try await leaveDuo(duo)
        }
        try await supabase.rpc("delete_my_account").execute()
    }

    // MARK: - Realtime (own app_user row)

    func appUserChannel(userId: UUID) -> RealtimeChannelV2 {
        supabase.realtimeV2.channel("app_user:\(userId.uuidString)")
    }

    /// Fires whenever my app_user row changes (e.g. partner left our active duo,
    /// or I switched duos on another device). Register before subscribing.
    func appUserUpdates(on channel: RealtimeChannelV2, userId: UUID) -> AsyncStream<Void> {
        let changes = channel.postgresChange(
            UpdateAction.self,
            schema: "public",
            table: "app_user",
            filter: .eq("id", value: userId.uuidString)
        )
        return AsyncStream { continuation in
            let task = Task {
                for await _ in changes { continuation.yield(()) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Models

/// Row returned by `my_duos()` — a duo_profile plus partner id/name.
struct MyDuo: Codable, Identifiable, Equatable {
    let id: UUID
    let memberA: UUID
    let memberB: UUID
    let photos: [String]
    let bio: String?
    let activeWeek: Int
    let status: String
    let createdAt: Date
    let partnerId: UUID
    let partnerName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case memberA = "member_a"
        case memberB = "member_b"
        case photos
        case bio
        case activeWeek = "active_week"
        case status
        case createdAt = "created_at"
        case partnerId = "partner_id"
        case partnerName = "partner_name"
    }

    var displayPartnerName: String {
        let trimmed = partnerName?.trimmingCharacters(in: .whitespaces) ?? ""
        return trimmed.isEmpty ? Copy.Duos.unnamedPartner : trimmed
    }
}

/// ISO-8601 week key stored in `duo_profile.active_week`, e.g. 202652.
enum WeekKey {
    static var current: Int { key(for: Date()) }

    static func key(for date: Date) -> Int {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone.current
        let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return (c.yearForWeekOfYear ?? 0) * 100 + (c.weekOfYear ?? 0)
    }
}
