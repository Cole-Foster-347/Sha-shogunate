import XCTest
@testable import oneshot

final class EmailValidationTests: XCTestCase {
    private func valid(_ s: String) -> Bool { AuthService.isValidEmail(s) }

    func testAcceptsEduAddresses() {
        XCTAssertTrue(valid("cole@uchicago.edu"))
        XCTAssertTrue(valid("first.last+roomeet@cs.stanford.edu"))
        XCTAssertTrue(valid("a_b-c%d@mail.school.edu"))
    }

    func testAcceptsUppercase() {
        XCTAssertTrue(valid("COLE@UCHICAGO.EDU"))
        XCTAssertTrue(valid("Cole@UChicago.Edu"))
    }

    func testTrimsSurroundingWhitespace() {
        XCTAssertTrue(valid("cole@uchicago.edu "), "AutoFill often appends a space")
        XCTAssertTrue(valid("  cole@uchicago.edu\n"))
        XCTAssertTrue(valid("\tcole@uchicago.edu"))
    }

    func testRejectsMalformed() {
        XCTAssertFalse(valid(""))
        XCTAssertFalse(valid("   "))
        XCTAssertFalse(valid("cole"))
        XCTAssertFalse(valid("cole@uchicago"), "missing TLD")
        XCTAssertFalse(valid("cole@uchicago.e"), "1-letter TLD")
        XCTAssertFalse(valid("@uchicago.edu"))
        XCTAssertFalse(valid("cole@.edu"))
        XCTAssertFalse(valid("cole@@uchicago.edu"))
        XCTAssertFalse(valid("co le@uchicago.edu"), "inner whitespace")
        XCTAssertFalse(valid("cole@uchicago.edu1"))
    }

    func testFormatOnlyNotEduGate() {
        // .edu is enforced server-side by the before-user-created hook (CLAUDE.md §2);
        // the client check is format only.
        XCTAssertTrue(valid("someone@gmail.com"))
    }
}

final class RequestCancellationTests: XCTestCase {
    func testCancellationErrorsAreRecognised() {
        XCTAssertTrue(CancellationError().isRequestCancellation)
        XCTAssertTrue(URLError(.cancelled).isRequestCancellation)
        XCTAssertTrue(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled).isRequestCancellation)
    }

    func testOtherErrorsAreNot() {
        XCTAssertFalse(URLError(.timedOut).isRequestCancellation)
        XCTAssertFalse(URLError(.notConnectedToInternet).isRequestCancellation)
        XCTAssertFalse(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut).isRequestCancellation)
        XCTAssertFalse(NSError(domain: "other", code: NSURLErrorCancelled).isRequestCancellation)
        XCTAssertFalse(CheckInError.wrongCode.isRequestCancellation)
    }
}

/// CLAUDE.md §9: "Copy Reference (use exactly)".
final class CanonicalCopyTests: XCTestCase {
    func testSection9CopyIsExact() {
        XCTAssertEqual(Copy.tagline, "Meet as a pair. 45 minutes. Zero pressure.")
        XCTAssertEqual(Copy.browseLine, "IRL > DMs")
        XCTAssertEqual(Copy.likeButton, "Like")
        XCTAssertEqual(Copy.pendingTray, "Your partner liked this duo — you in?")
        XCTAssertEqual(Copy.matchToast, "You matched — say hi?")
        XCTAssertEqual(Copy.checkInPrompt, "Check in: read your code 'PINE' to your match, then enter theirs within 10 minutes.")
        XCTAssertEqual(Copy.gracePrompt, "Your match checked in. Running late? You have 5 more minutes.")
        XCTAssertEqual(Copy.weeklyReset, "New week — same wing or switching it up?")
        XCTAssertEqual(Copy.leaveDuoConfirm, "Leaving ends this duo and its matches. Sure?")
    }
}
