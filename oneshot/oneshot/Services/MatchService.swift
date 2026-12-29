import Foundation
import Supabase
import Realtime
import CoreLocation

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

    /// App-level channel for live match INSERTs + UPDATEs. RLS (match_read) already
    /// restricts delivered rows to matches this user participates in.
    func matchChannel(activeDuoId: UUID) -> RealtimeChannelV2 {
        supabase.realtimeV2.channel("match:\(activeDuoId.uuidString)")
    }

    /// A live change to a match touching the active duo (§8: inserts + updates).
    enum MatchChange {
        case inserted(DuoMatchDTO)
        case updated(DuoMatchDTO)
    }

    /// Live match INSERTs and UPDATEs for the active duo. A Realtime postgres filter
    /// can't express `duo_a OR duo_b`, so we register one listener per column.
    /// Register before subscribing.
    func matchChanges(on channel: RealtimeChannelV2, activeDuoId: UUID) -> AsyncStream<MatchChange> {
        let id = activeDuoId.uuidString
        let insertsA = channel.postgresChange(InsertAction.self, schema: "public", table: "match",
                                              filter: .eq("duo_a", value: id))
        let insertsB = channel.postgresChange(InsertAction.self, schema: "public", table: "match",
                                              filter: .eq("duo_b", value: id))
        let updatesA = channel.postgresChange(UpdateAction.self, schema: "public", table: "match",
                                              filter: .eq("duo_a", value: id))
        let updatesB = channel.postgresChange(UpdateAction.self, schema: "public", table: "match",
                                              filter: .eq("duo_b", value: id))
        return AsyncStream { continuation in
            let decoder = JSONDecoder()
            let tasks = [
                Task {
                    for await c in insertsA {
                        if let m = try? c.decodeRecord(as: DuoMatchDTO.self, decoder: decoder) { continuation.yield(.inserted(m)) }
                    }
                },
                Task {
                    for await c in insertsB {
                        if let m = try? c.decodeRecord(as: DuoMatchDTO.self, decoder: decoder) { continuation.yield(.inserted(m)) }
                    }
                },
                Task {
                    for await c in updatesA {
                        if let m = try? c.decodeRecord(as: DuoMatchDTO.self, decoder: decoder) { continuation.yield(.updated(m)) }
                    }
                },
                Task {
                    for await c in updatesB {
                        if let m = try? c.decodeRecord(as: DuoMatchDTO.self, decoder: decoder) { continuation.yield(.updated(m)) }
                    }
                },
            ]
            continuation.onTermination = { _ in tasks.forEach { $0.cancel() } }
        }
    }

    /// Current `match.status` (active | cancelled | completed), nil if not visible.
    func fetchMatchStatus(matchId: UUID) async throws -> String? {
        struct Row: Decodable { let status: String }
        let rows: [Row] = try await supabase
            .from("match").select("status")
            .eq("id", value: matchId.uuidString)
            .limit(1)
            .execute().value
        return rows.first?.status
    }

    /// Live status + meetup-spot changes for one open match (match UPDATEs). Register
    /// before subscribing.
    func matchRowUpdates(on channel: RealtimeChannelV2, matchId: UUID) -> AsyncStream<MatchLiveRow> {
        let changes = channel.postgresChange(
            UpdateAction.self,
            schema: "public",
            table: "match",
            filter: .eq("id", value: matchId.uuidString)
        )
        return AsyncStream { continuation in
            let task = Task {
                for await change in changes {
                    if let row = try? change.decodeRecord(as: MatchLiveRow.self, decoder: JSONDecoder()) {
                        continuation.yield(row)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Meetup spot (0012: a public VENUE, never a user's position)

    func fetchMeetupSpot(matchId: UUID) async throws -> MeetupSpot? {
        let rows: [MeetupSpot] = try await supabase
            .from("match")
            .select("meetup_name, meetup_address, meetup_lat, meetup_lng")
            .eq("id", value: matchId.uuidString)
            .limit(1)
            .execute().value
        return rows.first.flatMap { $0.isSet ? $0 : nil }
    }

    /// Pin / change the venue. The RPC also posts a "📍 Meetup spot: …" chat line.
    func setMeetupSpot(matchId: UUID, place: Place) async throws {
        struct Params: Encodable {
            let p_match_id: String
            let p_name: String
            let p_address: String
            let p_lat: Double
            let p_lng: Double
        }
        try await supabase
            .rpc("set_meetup_spot", params: Params(
                p_match_id: matchId.uuidString,
                p_name: place.name,
                p_address: place.address,
                p_lat: place.coordinate.latitude,
                p_lng: place.coordinate.longitude
            ))
            .execute()
    }

    /// Live meetup-spot changes for one match (match UPDATEs). Register before subscribing.
    func meetupUpdates(on channel: RealtimeChannelV2, matchId: UUID) -> AsyncStream<MeetupSpot?> {
        let changes = channel.postgresChange(
            UpdateAction.self,
            schema: "public",
            table: "match",
            filter: .eq("id", value: matchId.uuidString)
        )
        return AsyncStream { continuation in
            let task = Task {
                for await change in changes {
                    if let spot = try? change.decodeRecord(as: MeetupSpot.self, decoder: JSONDecoder()) {
                        continuation.yield(spot.isSet ? spot : nil)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The parts of a live `match` UPDATE an open chat cares about.
struct MatchLiveRow: Decodable {
    let status: String
    let spot: MeetupSpot

    init(from decoder: Decoder) throws {
        struct StatusOnly: Decodable { let status: String }
        status = try StatusOnly(from: decoder).status
        spot = try MeetupSpot(from: decoder)
    }

    var isActive: Bool { status == "active" }
}

/// The match's pinned venue (columns from 0012_meetup_spot.sql).
struct MeetupSpot: Decodable, Equatable {
    let name: String?
    let address: String?
    let lat: Double?
    let lng: Double?

    enum CodingKeys: String, CodingKey {
        case name = "meetup_name"
        case address = "meetup_address"
        case lat = "meetup_lat"
        case lng = "meetup_lng"
    }

    var isSet: Bool { name != nil && lat != nil && lng != nil }

    var location: CLLocation? {
        guard let lat, let lng else { return nil }
        return CLLocation(latitude: lat, longitude: lng)
    }
}
