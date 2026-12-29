import Foundation
import Supabase

/// Trust & safety writes — report a duo, or block one (CLAUDE.md §2 "Trust + report/block").
///
/// Two independent actions, both scoped to the current user / active duo:
///   - `report`: insert one `report` row (reporter_user_id = auth.uid()). Content flag; the
///     target keeps showing until you also block it.
///   - `block`: insert one `block` row (blocker_duo_id = our active duo). BrowseService already
///     filters blocked targets out of the stack, so a blocked duo disappears and never returns.
///
/// Writes only `report` / `block` — never OneShot's dead tables. RLS (migration 0002) enforces
/// reporter_user_id = auth.uid() and is_duo_member(blocker_duo_id).
@MainActor
class ReportBlockService {
    private let supabase = SupabaseConfig.shared.client
    private let authService: AuthService

    init(authService: AuthService) {
        self.authService = authService
    }

    /// Block a target duo as our active duo. Idempotent: a duplicate (already-blocked) is a no-op.
    /// - Parameters:
    ///   - blockerDuoId: our active duo (must be one I'm a member of — RLS enforces this).
    ///   - blockedDuoId: the duo to hide.
    /// - Returns: true if a new block row was inserted; false if it already existed.
    @discardableResult
    func block(blockerDuoId: UUID, blockedDuoId: UUID) async throws -> Bool {
        struct BlockInsert: Encodable {
            let blockerDuoId: String
            let blockedDuoId: String
            enum CodingKeys: String, CodingKey {
                case blockerDuoId = "blocker_duo_id"
                case blockedDuoId = "blocked_duo_id"
            }
        }

        do {
            try await supabase
                .from("block")
                .insert(BlockInsert(
                    blockerDuoId: blockerDuoId.uuidString,
                    blockedDuoId: blockedDuoId.uuidString
                ))
                .execute()
            Analytics.track(.blockSet, ["blocked_duo_id": blockedDuoId.uuidString])
            print("✅ block: \(blockerDuoId) -> \(blockedDuoId)")
            return true
        } catch {
            // unique(blocker_duo_id, blocked_duo_id) -> 23505 if already blocked.
            let desc = "\(error)".lowercased()
            if desc.contains("23505") || desc.contains("duplicate") {
                print("ℹ️ already blocked \(blockedDuoId)")
                return false
            }
            throw ReportBlockError.blockFailed(error.localizedDescription)
        }
    }

    /// Block the OTHER duo in a match, then cancel the match (§2 "cancel match on leave").
    /// Used from Chat, where blocking someone you've matched with should also end the match
    /// so neither side can keep messaging.
    func blockMatch(matchId: UUID) async throws {
        let (mine, other) = try await duos(inMatch: matchId)
        try await block(blockerDuoId: mine, blockedDuoId: other)
        do {
            try await supabase
                .from("match")
                .update(["status": "cancelled"])
                .eq("id", value: matchId.uuidString)
                .execute()
            print("✅ match cancelled after block: \(matchId)")
        } catch {
            // The block already succeeded; surface the cancel failure but don't undo the block.
            throw ReportBlockError.blockFailed(error.localizedDescription)
        }
    }

    /// Report the OTHER duo in a match (ties the report to the match for context).
    func reportMatch(matchId: UUID, reason: ReportReason, note: String? = nil) async throws {
        let (_, other) = try await duos(inMatch: matchId)
        try await report(targetDuoId: other, reason: reason.rawValue, note: note, matchId: matchId)
    }

    /// Resolve (my duo, the other duo) for a canonical `match` row — by
    /// membership, not active_duo_id: the match may belong to one of my duos
    /// that isn't active right now (multiple duos, §2).
    private func duos(inMatch matchId: UUID) async throws -> (mine: UUID, other: UUID) {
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
        guard let m = matches.first else { throw ReportBlockError.blockFailed("Match not found.") }

        struct DuoRow: Decodable { let id: UUID }
        let mineRows: [DuoRow] = try await supabase
            .from("duo_profile").select("id")
            .in("id", values: [m.duoA.uuidString, m.duoB.uuidString])
            .or("member_a.eq.\(me.uuidString),member_b.eq.\(me.uuidString)")
            .limit(1)
            .execute().value
        guard let mine = mineRows.first?.id else { throw ReportBlockError.noActiveDuo }

        return (mine, m.duoA == mine ? m.duoB : m.duoA)
    }

    /// File a report against a target duo. Optionally tied to a match (nil from Browse).
    /// - Parameters:
    ///   - targetDuoId: the duo being reported.
    ///   - reason: a short category (see `ReportReason`).
    ///   - note: optional free-text detail.
    ///   - matchId: the match this arose in, if any.
    func report(targetDuoId: UUID, reason: String, note: String? = nil, matchId: UUID? = nil) async throws {
        let me = try authService.getCurrentUserId()

        struct ReportInsert: Encodable {
            let reporterUserId: String
            let targetDuoId: String
            let matchId: String?
            let reason: String
            let note: String?
            enum CodingKeys: String, CodingKey {
                case reporterUserId = "reporter_user_id"
                case targetDuoId = "target_duo_id"
                case matchId = "match_id"
                case reason
                case note
            }
        }

        do {
            try await supabase
                .from("report")
                .insert(ReportInsert(
                    reporterUserId: me.uuidString,
                    targetDuoId: targetDuoId.uuidString,
                    matchId: matchId?.uuidString,
                    reason: reason,
                    note: note
                ))
                .execute()
            Analytics.track(.reportSent, ["target_duo_id": targetDuoId.uuidString, "reason": reason])
            print("✅ report: \(me) -> \(targetDuoId) (\(reason))")
        } catch {
            throw ReportBlockError.reportFailed(error.localizedDescription)
        }
    }
}

/// The standard report categories offered in the UI.
enum ReportReason: String, CaseIterable, Identifiable {
    case inappropriatePhotos = "Inappropriate photos"
    case harassment          = "Harassment or abuse"
    case spam                = "Spam or scam"
    case fakeProfile         = "Fake profile"
    case other               = "Something else"

    var id: String { rawValue }
}

enum ReportBlockError: LocalizedError {
    case blockFailed(String)
    case reportFailed(String)
    case noActiveDuo

    var errorDescription: String? {
        switch self {
        case .blockFailed(let m):  return "Couldn't block this duo: \(m)"
        case .reportFailed(let m): return "Couldn't send your report: \(m)"
        case .noActiveDuo:         return "You need an active duo before you can block."
        }
    }
}
