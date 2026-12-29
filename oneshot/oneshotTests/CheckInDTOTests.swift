import XCTest
@testable import oneshot

/// Shared builders for check-in tests.
enum CheckInFixtures {
    static let mine = UUID(uuidString: "11111111-AAAA-4BBB-8CCC-000000000001")!
    static let other = UUID(uuidString: "22222222-AAAA-4BBB-8CCC-000000000002")!

    /// Postgres-style timestamptz string for a date (6-digit fraction, +00:00).
    static func postgresTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxxxx"
        return f.string(from: date)
    }

    static func dto(
        openedAt: String = "2026-12-29T04:03:13.102642+00:00",
        windowSecs: Int = 600,
        arrived: [String: Bool] = [:],
        status: String = "open"
    ) -> CheckInDTO {
        CheckInDTO(
            id: UUID(),
            matchId: UUID(),
            code: nil,
            openedAt: openedAt,
            windowSecs: windowSecs,
            arrived: arrived,
            status: status
        )
    }
}

final class CheckInDTOTests: XCTestCase {
    private let mine = CheckInFixtures.mine

    // MARK: hasArrived

    func testHasArrivedWithLowercaseKey() {
        let dto = CheckInFixtures.dto(arrived: [mine.uuidString.lowercased(): true])
        XCTAssertTrue(dto.hasArrived(mine))
    }

    func testHasArrivedWithUppercaseKey() {
        let dto = CheckInFixtures.dto(arrived: [mine.uuidString.uppercased(): true])
        XCTAssertTrue(dto.hasArrived(mine))
    }

    func testHasArrivedFalseWhenMissingOrFalse() {
        XCTAssertFalse(CheckInFixtures.dto().hasArrived(mine))
        XCTAssertFalse(CheckInFixtures.dto(arrived: [mine.uuidString.lowercased(): false]).hasArrived(mine))
        XCTAssertFalse(CheckInFixtures.dto(arrived: [CheckInFixtures.other.uuidString.lowercased(): true]).hasArrived(mine))
    }

    // MARK: openedAtDate

    func testOpenedAtParsesPostgresSixDigitFraction() throws {
        let dto = CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13.102642+00:00")
        let date = try XCTUnwrap(dto.openedAtDate, "Postgres 6-digit fractional timestamps must parse")
        let whole = try XCTUnwrap(CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13+00:00").openedAtDate)
        XCTAssertEqual(date.timeIntervalSince(whole), 0.102642, accuracy: 0.001)
    }

    func testOpenedAtParsesThreeDigitFractionAndZulu() {
        XCTAssertNotNil(CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13.102Z").openedAtDate)
        XCTAssertNotNil(CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13.1+00:00").openedAtDate)
    }

    func testOpenedAtParsesWithoutFraction() throws {
        let date = try XCTUnwrap(CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13+00:00").openedAtDate)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2026, 12, 29, 4, 3, 13])
    }

    func testOpenedAtHonoursNonUTCOffset() throws {
        let utc = try XCTUnwrap(CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13+00:00").openedAtDate)
        let cst = try XCTUnwrap(CheckInFixtures.dto(openedAt: "2026-12-28T22:03:13-06:00").openedAtDate)
        XCTAssertEqual(utc, cst)
    }

    func testOpenedAtGarbageIsNil() {
        XCTAssertNil(CheckInFixtures.dto(openedAt: "").openedAtDate)
        XCTAssertNil(CheckInFixtures.dto(openedAt: "not a date").openedAtDate)
    }

    // MARK: windowEnds / isComplete

    func testWindowEndsAddsWindowSecs() throws {
        let dto = CheckInFixtures.dto(openedAt: "2026-12-29T04:03:13.102642+00:00", windowSecs: 600)
        let opened = try XCTUnwrap(dto.openedAtDate)
        let ends = try XCTUnwrap(dto.windowEnds)
        XCTAssertEqual(ends.timeIntervalSince(opened), 600, accuracy: 0.0001)
    }

    func testWindowEndsNilWhenOpenedAtUnparseable() {
        XCTAssertNil(CheckInFixtures.dto(openedAt: "nope").windowEnds)
    }

    func testIsComplete() {
        XCTAssertTrue(CheckInFixtures.dto(status: "complete").isComplete)
        XCTAssertFalse(CheckInFixtures.dto(status: "open").isComplete)
        XCTAssertFalse(CheckInFixtures.dto(status: "expired").isComplete)
    }

    // MARK: Decoding

    func testDecodesSnakeCaseRow() throws {
        let json = """
        {"id":"9E2F1D3C-0000-4000-8000-000000000001","match_id":"9E2F1D3C-0000-4000-8000-000000000002",
         "code":null,"opened_at":"2026-12-29T04:03:13.102642+00:00","window_secs":600,
         "arrived":{"\(mine.uuidString.lowercased())":true},"status":"open"}
        """
        let dto = try JSONDecoder().decode(CheckInDTO.self, from: Data(json.utf8))
        XCTAssertEqual(dto.windowSecs, 600)
        XCTAssertNil(dto.code)
        XCTAssertTrue(dto.hasArrived(mine))
        XCTAssertNotNil(dto.openedAtDate)
    }
}

final class CheckInErrorTests: XCTestCase {
    private func error(_ message: String) -> Error {
        NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func testTokenMapping() {
        func assertMaps(_ message: String, _ expected: CheckInError, line: UInt = #line) {
            XCTAssertEqual(String(describing: CheckInError(from: error(message))),
                           String(describing: expected), line: line)
        }
        assertMaps("wrong_code", .wrongCode)
        assertMaps("ERROR: no_open_checkin (P0001)", .noOpenCheckIn)
        assertMaps("not_participant", .notParticipant)
        assertMaps("match_inactive", .matchInactive)
    }

    func testUnknownMessageFallsThroughToOther() {
        let mapped = CheckInError(from: error("connection reset"))
        guard case .other(let msg) = mapped else { return XCTFail("expected .other, got \(mapped)") }
        XCTAssertEqual(msg, "connection reset")
        XCTAssertEqual(mapped.errorDescription, "connection reset")
    }

    func testDescriptionsAreNonEmpty() {
        let all: [CheckInError] = [.wrongCode, .locked, .noOpenCheckIn, .notParticipant, .matchInactive]
        for e in all {
            XCTAssertFalse((e.errorDescription ?? "").isEmpty, "\(e)")
        }
    }
}
