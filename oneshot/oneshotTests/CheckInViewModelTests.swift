import XCTest
@testable import oneshot

@MainActor
final class CheckInViewModelTests: XCTestCase {
    private let mine = CheckInFixtures.mine
    private let other = CheckInFixtures.other
    /// Whole-second open time so arithmetic below is exact.
    private let opened = Date(timeIntervalSince1970: 1_798_516_993) // 2026-12-29T04:03:13Z

    private func makeVM(
        arrived: [UUID] = [],
        windowSecs: Int = 600,
        status: String = "open",
        now offset: TimeInterval = 0,
        code: String = "PINE"
    ) -> CheckInViewModel {
        var map: [String: Bool] = [:]
        for id in arrived { map[id.uuidString.lowercased()] = true }
        let dto = CheckInFixtures.dto(
            openedAt: CheckInFixtures.postgresTimestamp(opened),
            windowSecs: windowSecs,
            arrived: map,
            status: status
        )
        let vm = CheckInViewModel(sample: dto, myCode: code, mine: mine, other: other)
        vm.now = opened.addingTimeInterval(offset)
        return vm
    }

    // MARK: Arrival state

    func testNobodyArrived() {
        let vm = makeVM()
        XCTAssertFalse(vm.iHaveArrived)
        XCTAssertFalse(vm.matchHasArrived)
        XCTAssertFalse(vm.isInGrace)
        XCTAssertFalse(vm.isComplete)
    }

    func testOnlyMatchArrivedIsGrace() {
        let vm = makeVM(arrived: [other])
        XCTAssertFalse(vm.iHaveArrived)
        XCTAssertTrue(vm.matchHasArrived)
        XCTAssertTrue(vm.isInGrace)
    }

    func testOnlyIArrivedIsNotGrace() {
        let vm = makeVM(arrived: [mine])
        XCTAssertTrue(vm.iHaveArrived)
        XCTAssertFalse(vm.matchHasArrived)
        XCTAssertFalse(vm.isInGrace)
    }

    func testBothArrivedIsNotGrace() {
        let vm = makeVM(arrived: [mine, other], status: "complete")
        XCTAssertTrue(vm.iHaveArrived)
        XCTAssertTrue(vm.matchHasArrived)
        XCTAssertFalse(vm.isInGrace)
        XCTAssertTrue(vm.isComplete)
    }

    func testNoCheckInMeansNothingArrived() {
        let vm = makeVM(arrived: [mine, other])
        vm.checkIn = nil
        XCTAssertFalse(vm.iHaveArrived)
        XCTAssertFalse(vm.matchHasArrived)
        XCTAssertNil(vm.deadline)
        XCTAssertEqual(vm.secondsLeft, 0)
        XCTAssertFalse(vm.windowPassed)
        XCTAssertEqual(vm.prompt, "")
    }

    // MARK: Deadline (+300s grace only when match arrived and I haven't)

    func testDeadlineIsWindowEndWithoutGrace() throws {
        for arrived in [[], [mine], [mine, other]] {
            let vm = makeVM(arrived: arrived)
            let deadline = try XCTUnwrap(vm.deadline)
            XCTAssertEqual(deadline.timeIntervalSince(opened), 600, accuracy: 0.001, "arrived: \(arrived)")
        }
    }

    func testDeadlineAddsGraceWhenMatchArrivedFirst() throws {
        let vm = makeVM(arrived: [other])
        let deadline = try XCTUnwrap(vm.deadline)
        XCTAssertEqual(deadline.timeIntervalSince(opened), 900, accuracy: 0.001)
    }

    func testDeadlineNilWhenOpenedAtUnparseable() {
        let vm = makeVM()
        vm.checkIn = CheckInFixtures.dto(openedAt: "garbage")
        XCTAssertNil(vm.deadline)
        XCTAssertEqual(vm.secondsLeft, 0)
        XCTAssertFalse(vm.windowPassed, "no deadline must not read as 'window passed'")
    }

    // MARK: Countdown

    func testSecondsLeftAndCountdownAtStart() {
        let vm = makeVM(now: 0)
        XCTAssertEqual(vm.secondsLeft, 600)
        XCTAssertEqual(vm.countdownText, "10:00")
        XCTAssertFalse(vm.windowPassed)
    }

    func testSecondsLeftRoundsDown() {
        let vm = makeVM(now: 1.5)
        XCTAssertEqual(vm.secondsLeft, 598)
        XCTAssertEqual(vm.countdownText, "9:58")
    }

    func testCountdownPadsSeconds() {
        let vm = makeVM(now: 600 - 65)
        XCTAssertEqual(vm.secondsLeft, 65)
        XCTAssertEqual(vm.countdownText, "1:05")
    }

    func testCountdownUnderAMinute() {
        let vm = makeVM(now: 600 - 9)
        XCTAssertEqual(vm.countdownText, "0:09")
    }

    func testWindowPassedClampsToZero() {
        let vm = makeVM(now: 601)
        XCTAssertEqual(vm.secondsLeft, 0)
        XCTAssertTrue(vm.windowPassed)
        XCTAssertEqual(vm.countdownText, "0:00")
    }

    func testGraceExtendsCountdownPastWindow() {
        let vm = makeVM(arrived: [other], now: 700)
        XCTAssertFalse(vm.windowPassed)
        XCTAssertEqual(vm.secondsLeft, 200)
        XCTAssertEqual(vm.countdownText, "3:20")
    }

    func testGraceEventuallyPasses() {
        let vm = makeVM(arrived: [other], now: 901)
        XCTAssertTrue(vm.windowPassed)
    }

    // MARK: canSubmit

    func testCanSubmitRules() {
        let vm = makeVM()
        vm.draft = ""
        XCTAssertFalse(vm.canSubmit, "empty draft")
        vm.draft = "   "
        XCTAssertFalse(vm.canSubmit, "whitespace-only draft")
        vm.draft = "\n \n"
        XCTAssertFalse(vm.canSubmit, "newline-only draft (submit() would no-op)")
        vm.draft = "OAK"
        XCTAssertTrue(vm.canSubmit)
        vm.isSubmitting = true
        XCTAssertFalse(vm.canSubmit, "already submitting")
    }

    func testCannotSubmitOnceArrived() {
        let vm = makeVM(arrived: [mine])
        vm.draft = "OAK"
        XCTAssertFalse(vm.canSubmit)
    }

    func testCanSubmitEvenAfterWindowPassed() {
        // The window is soft (§7 step 8): you can still check in late.
        let vm = makeVM(now: 10_000)
        vm.draft = "OAK"
        XCTAssertTrue(vm.windowPassed)
        XCTAssertTrue(vm.canSubmit)
    }

    // MARK: Copy

    func testPromptIncludesMyCodeAndMinutes() {
        let vm = makeVM(windowSecs: 600, code: "PINE")
        XCTAssertTrue(vm.prompt.contains("'PINE'"), vm.prompt)
        XCTAssertTrue(vm.prompt.contains("10 minutes"), vm.prompt)
        XCTAssertTrue(vm.prompt.hasPrefix("Check in:"), vm.prompt)
    }

    func testPromptUsesRowWindowAndFloorsAtOneMinute() {
        XCTAssertTrue(makeVM(windowSecs: 900).prompt.contains("15 minutes"))
        XCTAssertTrue(makeVM(windowSecs: 30).prompt.contains("1 minutes"))
    }

    func testPromptWithoutCodeOmitsQuotes() {
        let vm = makeVM()
        vm.myCode = nil
        XCTAssertFalse(vm.prompt.contains("'"), vm.prompt)
        XCTAssertTrue(vm.prompt.contains("10 minutes"))
    }

    func testGracePromptIsCanonicalCopy() {
        XCTAssertEqual(makeVM().gracePrompt, "Your match checked in. Running late? You have 5 more minutes.")
        XCTAssertEqual(makeVM().gracePrompt, Copy.gracePrompt)
    }
}
