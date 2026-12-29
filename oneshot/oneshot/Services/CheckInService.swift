import Foundation
import Supabase
import Realtime

/// Canonical check-in for a match (CLAUDE.md §7 step 8, §8 Realtime).
///
/// Each duo gets its OWN one-word code (0009_checkin_two_codes.sql) and can only
/// read its own — RLS on `check_in_code` hides the other duo's. To check in you
/// enter THEIR code, which you can only get by hearing it in person. When both
/// duos are in, the row flips to `complete` and the other phone learns about it
/// over Realtime (channel `checkin:<matchId>`).
///
/// All writes go through the security-definer functions (0007/0009); clients
/// have no write policy on `check_in`. The code is judged server-side, wrong
/// guesses are counted, and the secret never sits on the Realtime-visible row.
///
/// No GPS, ever (§4.2) — a check-in is a bool plus a timestamp.
@MainActor
class CheckInService {
    private let supabase = SupabaseConfig.shared.client
    private let authService: AuthService

    init(authService: AuthService) {
        self.authService = authService
    }

    /// Open the check-in for a match, or join the one already open.
    /// Idempotent — whoever taps first mints the code, the partner gets it back.
    func open(matchId: UUID) async throws -> CheckInDTO {
        do {
            let row: CheckInDTO = try await supabase
                .rpc("open_check_in", params: ["p_match_id": matchId.uuidString])
                .execute()
                .value
            Analytics.track(.checkinOpened, ["match_id": matchId.uuidString])
            return row
        } catch {
            throw CheckInError(from: error)
        }
    }

    /// The open check-in for a match, if there is one. Read-only; does not mint a code.
    func fetchOpen(matchId: UUID) async throws -> CheckInDTO? {
        let rows: [CheckInDTO] = try await supabase
            .from("check_in")
            .select()
            .eq("match_id", value: matchId.uuidString)
            .eq("status", value: "open")
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    /// My duo's code for this check-in — the one I show the other duo.
    /// RLS returns only my duo's row, so this can never leak theirs.
    func myCode(checkInId: UUID) async throws -> String? {
        struct CodeRow: Decodable { let code: String }
        let rows: [CodeRow] = try await supabase
            .from("check_in_code")
            .select("code")
            .eq("check_in_id", value: checkInId.uuidString)
            .limit(1)
            .execute()
            .value
        return rows.first?.code
    }

    /// Mark my duo arrived by entering the OTHER duo's code. Judged server-side;
    /// a wrong code throws `.wrongCode`, too many throws `.locked`.
    @discardableResult
    func arrive(matchId: UUID, code: String) async throws -> CheckInDTO {
        struct ArriveResponse: Decodable {
            let result: String
            let checkIn: CheckInDTO
            enum CodingKeys: String, CodingKey { case result; case checkIn = "check_in" }
        }
        let response: ArriveResponse
        do {
            response = try await supabase
                .rpc("checkin_arrive", params: [
                    "p_match_id": matchId.uuidString,
                    "p_code": code
                ])
                .execute()
                .value
        } catch {
            throw CheckInError(from: error)
        }
        switch response.result {
        case "ok":
            Analytics.track(.checkinSuccess, ["match_id": matchId.uuidString])
            return response.checkIn
        case "already_arrived":
            return response.checkIn
        case "wrong_code": throw CheckInError.wrongCode
        case "locked":     throw CheckInError.locked
        default:           throw CheckInError.other(response.result)
        }
    }

    /// (my duo, the other duo) for a match — so the UI can tell "I'm here" from
    /// "they're here" in the `arrived` map. Resolved by membership, NOT
    /// active_duo_id: you can be in several duos and the match may belong to
    /// one that isn't active right now.
    func duoIds(inMatch matchId: UUID) async throws -> (mine: UUID, other: UUID) {
        let me = try authService.getCurrentUserId()

        struct MatchRow: Decodable {
            let duoA: UUID
            let duoB: UUID
            enum CodingKeys: String, CodingKey { case duoA = "duo_a"; case duoB = "duo_b" }
        }
        let matches: [MatchRow] = try await supabase
            .from("match").select("duo_a,duo_b")
            .eq("id", value: matchId.uuidString)
            .limit(1)
            .execute().value
        guard let m = matches.first else { throw CheckInError.notParticipant }

        struct DuoRow: Decodable { let id: UUID }
        let mineRows: [DuoRow] = try await supabase
            .from("duo_profile").select("id")
            .in("id", values: [m.duoA.uuidString, m.duoB.uuidString])
            .or("member_a.eq.\(me.uuidString),member_b.eq.\(me.uuidString)")
            .limit(1)
            .execute().value
        guard let mine = mineRows.first?.id else { throw CheckInError.notParticipant }

        return (mine, m.duoA == mine ? m.duoB : m.duoA)
    }

    // MARK: - Realtime (§8: listen to check_in updates for the match)

    /// Channel for a match's check-in. Register `checkInChanges` BEFORE `subscribe()`.
    func channel(matchId: UUID) -> RealtimeChannelV2 {
        supabase.realtimeV2.channel("checkin:\(matchId.uuidString)")
    }

    /// Stream of check_in rows for this match as they appear and change.
    /// INSERT carries the partner opening the check-in; UPDATE carries an arrival.
    func checkInChanges(on channel: RealtimeChannelV2, matchId: UUID) -> AsyncStream<CheckInDTO> {
        let inserts = channel.postgresChange(
            InsertAction.self,
            schema: "public",
            table: "check_in",
            filter: .eq("match_id", value: matchId.uuidString)
        )
        let updates = channel.postgresChange(
            UpdateAction.self,
            schema: "public",
            table: "check_in",
            filter: .eq("match_id", value: matchId.uuidString)
        )
        return AsyncStream { continuation in
            let insertTask = Task {
                for await change in inserts {
                    if let row = try? change.decodeRecord(as: CheckInDTO.self, decoder: JSONDecoder()) {
                        continuation.yield(row)
                    }
                }
            }
            let updateTask = Task {
                for await change in updates {
                    if let row = try? change.decodeRecord(as: CheckInDTO.self, decoder: JSONDecoder()) {
                        continuation.yield(row)
                    }
                }
            }
            continuation.onTermination = { _ in
                insertTask.cancel()
                updateTask.cancel()
            }
        }
    }
}

// MARK: - Errors

/// The tokens raised / returned by 0007 + 0009, mapped to something showable.
enum CheckInError: LocalizedError {
    case wrongCode
    case locked
    case noOpenCheckIn
    case notParticipant
    case matchInactive
    case other(String)

    init(from error: Error) {
        let msg = (error as? PostgrestError)?.message ?? error.localizedDescription
        if msg.contains("wrong_code") { self = .wrongCode }
        else if msg.contains("no_open_checkin") { self = .noOpenCheckIn }
        else if msg.contains("not_participant") { self = .notParticipant }
        else if msg.contains("match_inactive") { self = .matchInactive }
        else { self = .other(msg) }
    }

    var errorDescription: String? {
        switch self {
        case .wrongCode:      return "That's not their code — ask them to read it out."
        case .locked:         return "Too many wrong codes — try again in 15 minutes."
        case .noOpenCheckIn:  return "This check-in has already closed."
        case .notParticipant: return "You're not part of this match."
        case .matchInactive:  return "This match has ended."
        case .other(let m):   return m
        }
    }
}

// MARK: - Canonical DTO

/// Canonical `check_in` row (supabase/migrations/0001_init.sql).
/// `arrived` is keyed by duo_id: `{ "<duo_id>": true }`.
/// `code` is legacy (0007) and NULL on new rows — per-duo codes live in
/// `check_in_code` (0009) so the secret never rides on this shared row.
struct CheckInDTO: Codable, Identifiable, Equatable {
    let id: UUID
    let matchId: UUID
    let code: String?
    let openedAt: String
    let windowSecs: Int
    let arrived: [String: Bool]
    let status: String

    enum CodingKeys: String, CodingKey {
        case id
        case matchId = "match_id"
        case code
        case openedAt = "opened_at"
        case windowSecs = "window_secs"
        case arrived
        case status
    }

    var isComplete: Bool { status == "complete" }

    func hasArrived(_ duoId: UUID) -> Bool { arrived[duoId.uuidString.lowercased()] == true
        || arrived[duoId.uuidString] == true }

    /// `opened_at` as a Date. Postgres sends fractional seconds; ISO8601DateFormatter
    /// needs to be told about them, and older rows may not have them.
    var openedAtDate: Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFractional.date(from: openedAt) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: openedAt)
    }

    /// End of the soft window. Past it you can still check in (§7 step 8) — the
    /// UI just stops counting down.
    var windowEnds: Date? {
        openedAtDate?.addingTimeInterval(TimeInterval(windowSecs))
    }
}
