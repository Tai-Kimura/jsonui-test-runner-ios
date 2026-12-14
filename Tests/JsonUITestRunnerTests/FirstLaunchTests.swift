import XCTest
@testable import JsonUITestRunner

/// Who launches the app before a file's first case (spec §10.2), and how many
/// launches a test method makes as a result.
final class FirstLaunchTests: XCTestCase {

    private func decide(reopen: Bool = false, plan: Bool, runner: Bool) -> FirstLaunch.Decision {
        FirstLaunch.decide(reopen: reopen, planLaunches: plan, runnerLaunchesApp: runner)
    }

    /// Launches before the first case: the host's own (when it still makes
    /// one) plus the runner's.
    private func launchesBeforeFirstCase(plan: Bool, runner: Bool) -> Int {
        (runner ? 0 : 1) + (decide(plan: plan, runner: runner) == .none ? 0 : 1)
    }

    func testAFileWithALaunchMocksOrInitialStateLaunchesWithThePlan() {
        XCTAssertEqual(decide(plan: true, runner: false), .plan)
        XCTAssertEqual(decide(plan: true, runner: true), .plan)
    }

    func testWhenTheRunnerLaunchesAFileWithNothingToCarryStillLaunchesOnce() {
        XCTAssertEqual(decide(plan: false, runner: true), .plain)
    }

    func testTheOldContractLeavesAPlainFileToTheHostsLaunch() {
        XCTAssertEqual(decide(plan: false, runner: false), .none)
    }

    func testReopenLaunchesBeforeEachCaseAndNothingBeforeTheFile() {
        for plan in [false, true] {
            for runner in [false, true] {
                XCTAssertEqual(decide(reopen: true, plan: plan, runner: runner), .none)
            }
        }
    }

    func testOneLaunchPerMethodWhenTheRunnerLaunches() {
        XCTAssertEqual(launchesBeforeFirstCase(plan: true, runner: true), 1)
        XCTAssertEqual(launchesBeforeFirstCase(plan: false, runner: true), 1)
    }

    /// The measured shape (2026-12-14): a host that launches, a file with mocks.
    func testAHostThatLaunchesItselfKeepsTwoForAFileWithMocks() {
        XCTAssertEqual(launchesBeforeFirstCase(plan: true, runner: false), 2)
        XCTAssertEqual(launchesBeforeFirstCase(plan: false, runner: false), 1)
    }
}
