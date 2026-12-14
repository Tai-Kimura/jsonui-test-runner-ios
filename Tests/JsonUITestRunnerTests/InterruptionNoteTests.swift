import XCTest
@testable import JsonUITestRunner

/// An OS alert handled during a step is named in that step's failure, and
/// nothing else changes: the kind of failure, and the sentence when no alert
/// came.
final class InterruptionNoteTests: XCTestCase {

    func testWithoutAnAlertTheSentenceIsUnchanged() {
        XCTAssertEqual(InterruptionNote.reason("Element 'login' not found", titles: []), "Element 'login' not found")
        XCTAssertEqual(InterruptionNote.titles(["earlier step's alert"], since: 1), [])
    }

    func testTheAlertsTitleIsAppendedToTheFailure() {
        let reason = InterruptionNote.reason("Screen did not change", titles: ["Allow notifications?"])
        XCTAssertEqual(reason, "Screen did not change — during this step an OS alert was handled: 'Allow notifications?'.")
    }

    /// The note states a fact; it never says the alert caused the failure.
    func testTheNoteNamesNoCause() {
        let note = InterruptionNote.reason("", titles: ["A", "B"])
        XCTAssertEqual(note, " — during this step an OS alert was handled: 'A', 'B'.")
        for causal in ["because", "caused", "due to", "cause", "interrupted"] {
            XCTAssertFalse(note.lowercased().contains(causal), "the note must not say '\(causal)'")
        }
    }

    func testOnlyTheAlertsOfThisStepAreNamedEachOnce() {
        let log = ["before", "A", "B", "A"]
        XCTAssertEqual(InterruptionNote.titles(log, since: 1), ["A", "B"])
    }

    func testTheKindOfFailureIsTheUnderlyingErrors() {
        let underlying = ActionError.elementNotFound(id: "login")
        let wrapped = InterruptedStepError(underlying: underlying, titles: ["Allow?"])
        XCTAssertEqual(FailureClassifier.classify(wrapped), FailureClassifier.classify(underlying))
        XCTAssertNotNil(FailureClassifier.classify(wrapped))
        XCTAssertTrue(InterruptedStepError.unwrap(wrapped) is ActionError)
        XCTAssertEqual(wrapped.localizedDescription,
                       InterruptionNote.reason(underlying.localizedDescription, titles: ["Allow?"]))
    }

    func testAnErrorWithoutANoteIsItself() {
        let plain = ActionError.elementNotFound(id: "x")
        XCTAssertTrue(InterruptedStepError.unwrap(plain) is ActionError)
    }
}

/// The monitor records and declines; a failed step gains the titles, nothing else does.
final class InterruptionRecordOnlyTests: XCTestCase {

    func testTheMonitorRecordsAndLeavesTheAlertToTheHostAndXCTest() {
        var log: [String] = []
        XCTAssertFalse(InterruptionNote.record(label: "Allow tracking?", identifier: "", into: &log),
                       "returning true would stop the host's monitors and XCTest's default handling")
        XCTAssertFalse(InterruptionNote.record(label: "", identifier: "alert-id", into: &log))
        XCTAssertFalse(InterruptionNote.record(label: "", identifier: "", into: &log))
        XCTAssertEqual(log, ["Allow tracking?", "alert-id", "untitled alert"])
    }

    func testAFailedStepWithoutAnAlertThrowsItsOwnError() {
        let error = ActionError.elementNotFound(id: "x")
        let thrown = InterruptedStepError.noting(error, titles: [])
        XCTAssertFalse(thrown is InterruptedStepError)
        XCTAssertEqual(thrown.localizedDescription, error.localizedDescription)
    }

    func testAFailedStepWithAnAlertNamesIt() {
        let thrown = InterruptedStepError.noting(ActionError.elementNotFound(id: "x"), titles: ["Allow?"])
        XCTAssertEqual((thrown as? InterruptedStepError)?.titles, ["Allow?"])
    }

    func testANestedStepsNoteIsNotRepeated() {
        let inner = InterruptedStepError.noting(ActionError.elementNotFound(id: "x"), titles: ["Allow?"])
        let outer = InterruptedStepError.noting(inner, titles: ["Allow?"])
        XCTAssertEqual(outer.localizedDescription, inner.localizedDescription)
    }
}
