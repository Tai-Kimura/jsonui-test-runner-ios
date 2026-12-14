import XCTest

/// Look once before waiting for an element to exist.
///
/// `XCUIElement.waitForExistence(timeout:)` does not report an element that
/// is already there at once: its first answer comes after about a second
/// (XCTest's own check interval). Measured on one consumer app's full iOS
/// run (2026-12-14): 95% of the 5-second waits ended between 1.06 and 1.3 s
/// on elements that were already on screen — about 700 s of a 4,739 s run.
///
/// So every wait first asks `exists` once, and only waits when the element
/// is not there yet. The limit stays the caller's: the wait gets what is left
/// of it after the look, so a wait never runs past the deadline it was given,
/// and an element that never appears fails at the same limit, with the same
/// message, as before.
///
/// Pure over its closures, so the policy is tested without a simulator.
enum FirstLook {
    static func exists(
        timeout: TimeInterval,
        look: () -> Bool,
        wait: (TimeInterval) -> Bool,
        now: () -> Date = Date.init
    ) -> Bool {
        let deadline = now().addingTimeInterval(timeout)
        if look() { return true }
        let remaining = deadline.timeIntervalSince(now())
        return remaining > 0 && wait(remaining)
    }

    /// `element.exists`, else `element.waitForExistence` for what is left of
    /// `timeout`.
    static func exists(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        exists(timeout: timeout,
               look: { element.exists },
               wait: { element.waitForExistence(timeout: $0) })
    }
}
