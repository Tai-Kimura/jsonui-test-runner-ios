import Foundation

/// Whether the runner launches the app before a file's first case, and with
/// what (spec §10.2).
///
/// A host used to launch the app itself and then call `run`. When the file
/// has a `launch` block, mocks or an initialState, the runner has to launch
/// again — mocks have to be set before the screen fetches, and the payload
/// and the launch keys have to ride the launch — so the host's launch was
/// thrown away: two launches per test method (measured on one consumer app,
/// 2026-12-14: 295 launches for ~147 methods, 1,509 s, a third of the run).
///
/// With `TestRunnerConfig.runnerLaunchesApp` the host does not launch; the
/// runner makes the one launch: the plan's when there is one, else a plain
/// launch. The runner cannot reuse a launch it did not make, so a host that
/// still calls `app.launch()` itself keeps its two launches.
///
/// Pure, so the decision is tested without a simulator.
enum FirstLaunch {
    enum Decision: Equatable {
        /// The plan's file launch (its payload, the file's launch keys).
        case plan
        /// A launch with nothing of the file's riding it.
        case plain
        /// No launch here: the host launched, or each case launches.
        case none
    }

    /// `reopen`: each case launches (`caseIsolation: reopen`), so nothing
    /// happens before the first. `planLaunches`: the plan has a launch before
    /// the file.
    static func decide(reopen: Bool, planLaunches: Bool, runnerLaunchesApp: Bool) -> Decision {
        if reopen { return .none }
        if planLaunches { return .plan }
        return runnerLaunchesApp ? .plain : .none
    }
}
