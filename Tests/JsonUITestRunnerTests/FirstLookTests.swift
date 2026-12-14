import XCTest
@testable import JsonUITestRunner

/// Every wait for an element looks once before it waits: XCUITest's own wait
/// answers only after about a second, even for an element already there.
///
/// A fake clock stands in for the simulator: `wait` reports how long it was
/// given and advances the clock by it.
final class FirstLookTests: XCTestCase {

    private final class Probe {
        var t: TimeInterval = 0
        var looks = 0
        var waits: [TimeInterval] = []
        var now: Date { Date(timeIntervalSince1970: t) }
    }

    private func exists(present: Bool, appearsDuringWait: Bool = false, timeout: TimeInterval = 5,
                        lookCost: TimeInterval = 0, probe: Probe) -> Bool {
        FirstLook.exists(
            timeout: timeout,
            look: { probe.looks += 1; probe.t += lookCost; return present },
            wait: { given in probe.waits.append(given); probe.t += given; return appearsDuringWait },
            now: { probe.now })
    }

    func testAnElementAlreadyThereIsFoundWithoutWaiting() {
        let probe = Probe()
        XCTAssertTrue(exists(present: true, probe: probe))
        XCTAssertEqual(probe.looks, 1)
        XCTAssertEqual(probe.waits, [], "an element already there must not cost XCUITest's ~1 s wait")
        XCTAssertEqual(probe.t, 0)
    }

    func testAnElementNotYetThereIsWaitedForWithTheRestOfTheLimit() {
        let probe = Probe()
        XCTAssertTrue(exists(present: false, appearsDuringWait: true, timeout: 5, lookCost: 0.06, probe: probe))
        XCTAssertEqual(probe.waits.count, 1)
        XCTAssertEqual(probe.waits[0], 4.94, accuracy: 1e-6, "the look's time comes out of the limit")
    }

    func testAnElementThatNeverAppearsFailsAtTheSameLimit() {
        for limit in [5.0, 10.0, 15.0] {
            let probe = Probe()
            XCTAssertFalse(exists(present: false, timeout: limit, lookCost: 0.06, probe: probe))
            XCTAssertEqual(probe.t, limit, accuracy: 1e-6, "gives up at \(limit) s, not later and not sooner")
        }
    }

    func testALookThatUsesTheWholeLimitDoesNotWaitPastIt() {
        let probe = Probe()
        XCTAssertFalse(exists(present: false, timeout: 1, lookCost: 2, probe: probe))
        XCTAssertEqual(probe.waits, [])
    }

    func testAZeroLimitIsOneLook() {
        let probe = Probe()
        XCTAssertFalse(exists(present: false, timeout: 0, probe: probe))
        XCTAssertEqual(probe.looks, 1)
        XCTAssertEqual(probe.waits, [])
    }
}
