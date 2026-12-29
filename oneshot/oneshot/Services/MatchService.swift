import Foundation
import Supabase
import Realtime

/// Canonical matches: list the active duo's matches, resolve duos, and the live
/// match-insert feed. Matches are CREATED only by DB triggers (0004), never here.
@MainActor
class MatchService {
    private let supabase = SupabaseConfig.shared.client
    private let authService: AuthService

    init(authService: AuthService) {
        self.authService = authService
    }

    // MARK: - Canonical Matches (Roomeet backend)
    // Reads the canonical `match` table. RLS (match_read) already restricts visibility
    // to participants. Does not touch OneShot's dead swipe/pairs schema below.

    /// Active matches involving the current user's active duo (CLAUDE.md §4/§7).
    func fetchActiveMatches() async throws -> [DuoMatchDTO] {
        let me = try authService.getCurrentUserId()
        struct Row: Decodable {
            let activeDuoId: UUID?
            enum CodingKeys: String, CodingKey { case activeDuoId = "active_duo_id" }
        }
        let rows: [Row] = try await supabase
            .from("app_user").select("active_duo_id")
            .eq("id", value: me.uuidString)
            .execute().value
        guard let activeDuoId = rows.first?.activeDuoId else { return [] }

        return try await supabase
            .from("match")
            .select()
            .eq("status", value: "active")
            .or("duo_a.eq.\(activeDuoId.uuidString),duo_b.eq.\(activeDuoId.uuidString)")
            .order("created_at", ascending: false)
            .execute()
            .value
    }

    /// A single duo_profile by id (for resolving the matched duo's photos/bio).
    func fetchDuo(id: UUID) async throws -> DuoProfileDTO? {
        let rows: [DuoProfileDTO] = try await supabase
            .from("duo_profile").select()
            .eq("id", value: id.uuidString)
            .limit(1)
            .execute().value
        return rows.first
    }

    // MARK: - Realtime match detection (§8: channel match:<activeDuoId>)

    /// App-level channel for live match INSERTs. RLS (match_read) already restricts
    /// delivered rows to matches this user participates in; we scope to the active duo
    /// client-side (a Realtime postgres filter can't express duo_a OR duo_b).
    func matchChannel(activeDuoId: UUID) -> RealtimeChannelV2 {
        supabase.realtimeV2.channel("match:\(activeDuoId.uuidString)")
    }

    func matchInserts(on channel: RealtimeChannelV2) -> AsyncStream<DuoMatchDTO> {
        let changes = channel.postgresChange(InsertAction.self, schema: "public", table: "match")
        return AsyncStream { continuation in
            let task = Task {
                for await change in changes {
                    if let m = try? change.decodeRecord(as: DuoMatchDTO.self, decoder: JSONDecoder()) {
                        continuation.yield(m)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
