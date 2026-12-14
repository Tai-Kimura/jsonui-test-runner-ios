import Foundation

/// The OS alerts that interrupted a step, named in that step's failure.
///
/// A permission alert (notifications, tracking, ...) can appear at any moment
/// and take the tap meant for the app; XCTest's default interruption handling
/// (or the host's own monitor) presses a button and the step fails for a
/// reason its message does not show — only the xcresult's activities do.
/// Measured on one consumer app (2026-12-14): 18 red methods, every one an
/// alert at the first tap.
///
/// The runner only RECORDS: its monitor notes the alert's title and returns
/// false, so the host's monitors and XCTest's default handling run as before.
/// Nothing is dismissed, pressed or retried, and no step's verdict changes:
/// only the sentence of a step that failed anyway gains the titles.
///
/// The sentence states only that the alert was handled during the step; it
/// does not say the alert made the step fail.
///
/// Pure, so the window and the wording are tested without a simulator.
public enum InterruptionNote {
    /// The titles recorded since `start` (the log's count when the step
    /// began), each once, in the order they came.
    static func titles(_ log: [String], since start: Int) -> [String] {
        guard start < log.count else { return [] }
        var seen = Set<String>()
        return log[max(start, 0)...].filter { seen.insert($0).inserted }
    }

    /// What the runner's monitor does with an alert: note its title and
    /// answer false — "not handled here" — so the host's monitors and XCTest's
    /// default handling deal with it exactly as without the runner.
    static func record(label: String, identifier: String, into log: inout [String]) -> Bool {
        let title = label.isEmpty ? identifier : label
        log.append(title.isEmpty ? "untitled alert" : title)
        return false
    }

    /// The failure's sentence, with the alerts appended; unchanged when there
    /// were none.
    static func reason(_ base: String, titles: [String]) -> String {
        guard !titles.isEmpty else { return base }
        // A fact, never a cause: the alert was handled during the step. It
        // may or may not be why the step failed (one app's 18 reds stayed red
        // with the alerts gone; the cause was elsewhere).
        let names = titles.map { "'\($0)'" }.joined(separator: ", ")
        return base + " — during this step an OS alert was handled: \(names)."
    }
}

/// A step's error with the alerts that interrupted it. Its sentence is the
/// error's own plus `InterruptionNote.reason`; everything that looks at the
/// error's kind (the failure reason, setup / mock handling) sees `underlying`.
public struct InterruptedStepError: LocalizedError {
    public let underlying: Error
    public let titles: [String]

    public var errorDescription: String? {
        InterruptionNote.reason(underlying.localizedDescription, titles: titles)
    }

    /// The error a failed step throws: its own when no alert came (or a
    /// nested step already named them), else with the titles. Only a step
    /// that already failed reaches this; a passing step is never touched.
    static func noting(_ error: Error, titles: [String]) -> Error {
        if titles.isEmpty || error is InterruptedStepError { return error }
        return InterruptedStepError(underlying: error, titles: titles)
    }

    /// The error as it was thrown, under any interruption note.
    public static func unwrap(_ error: Error) -> Error {
        (error as? InterruptedStepError)?.underlying ?? error
    }
}
