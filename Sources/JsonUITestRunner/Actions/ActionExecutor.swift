import XCTest
#if canImport(CoreLocation)
import CoreLocation
#endif
#if canImport(Photos)
import Photos
#endif

/// Protocol for executing test actions
public protocol ActionExecutor {
    func execute(step: TestStep, in app: XCUIApplication) throws
    func execute(flowStep: FlowTestStep, in app: XCUIApplication) throws
    /// Notices the last actions left for the case's result (setSliderValue's
    /// landed value); emptied by the call.
    func drainWarnings() -> [String]
}

public extension ActionExecutor {
    /// An executor that leaves no notices.
    func drainWarnings() -> [String] { [] }
}

/// Errors that can occur during action execution
public enum ActionError: Error, LocalizedError {
    case elementNotFound(id: String)
    case unknownAction(action: String)
    case missingParameter(action: String, parameter: String)
    case timeout(id: String, timeout: Int)
    case timeoutAny(ids: [String], timeout: Int)
    case actionFailed(action: String, reason: String)
    /// `within` names an element that is not there (WithinScope).
    case containerNotFound(within: String, id: String)
    /// `within`'s container is there and holds no element with `id`.
    case notFoundWithin(id: String, within: String)
    /// waitFor / waitForAny with `within` ran out of time; `containerFound`
    /// says which of the two was missing.
    case timeoutWithin(ids: [String], within: String, containerFound: Bool, timeout: Int)

    public var errorDescription: String? {
        switch self {
        case .elementNotFound(let id):
            return "Element not found: '\(id)'"
        case .unknownAction(let action):
            return "Unknown action: '\(action)'"
        case .missingParameter(let action, let parameter):
            return "Missing parameter '\(parameter)' for action '\(action)'"
        case .timeout(let id, let timeout):
            return "Timeout waiting for element '\(id)' after \(timeout)ms"
        case .timeoutAny(let ids, let timeout):
            return "Timeout waiting for any of elements '\(ids.joined(separator: ", "))' after \(timeout)ms"
        case .actionFailed(let action, let reason):
            return "Action '\(action)' failed: \(reason)"
        case .containerNotFound(let within, let id):
            return "Element not found: " + WithinScope.containerNotFound(within: within, id: id)
        case .notFoundWithin(let id, let within):
            return "Element not found: " + WithinScope.targetNotFound(id: id, within: within)
        case .timeoutWithin(let ids, let within, let containerFound, let timeout):
            let joined = ids.joined(separator: ", ")
            return "Timeout after \(timeout)ms: " + (containerFound
                ? WithinScope.targetNotFound(id: joined, within: within)
                : WithinScope.containerNotFound(within: within, id: joined))
        }
    }
}

/// Default implementation of ActionExecutor using XCUITest
public class XCUITestActionExecutor: ActionExecutor {

    private let defaultTimeout: TimeInterval = 5.0
    private let platform: String
    /// Runtime variable store written by readText and read by the runner for @{name} substitution
    private let variables: VariableStore
    /// Optional sink for `screenshot` action captures. The runner wires this to
    /// attach the capture into the xcresult (named with test/case identity) so
    /// `jsonui-test artifacts pull` can collect it; the temp-dir PNG write in
    /// executeScreenshot is kept for backward compatibility.
    public var screenshotAttachmentHandler: ((String, XCUIScreenshot) -> Void)?
    /// Bundle used to resolve relative `addMedia` paths (the flattened test
    /// bundle). Defaults to the bundle this driver is compiled into, which is
    /// the consuming UITest bundle for both vendored-source and SPM setups.
    public var mediaBundle: Bundle?
    /// When the last `input` / `typeText` / `clear` ended. The keyboard can
    /// go away and come back after typing; `settleKeyboardAfterTyping` waits
    /// that out, and only after typing.
    private var lastTypedAt: Date?

    public init(platform: String = "ios", variables: VariableStore = VariableStore()) {
        self.platform = platform
        self.variables = variables
    }

    /// Notices an action leaves in the case's result (setSliderValue's landed
    /// value). The runner drains them after each action.
    private var collectedWarnings: [String] = []

    public func drainWarnings() -> [String] {
        let drained = collectedWarnings
        collectedWarnings = []
        return drained
    }

    public func execute(step: TestStep, in app: XCUIApplication) throws {
        guard let action = step.action else {
            throw ActionError.unknownAction(action: "nil")
        }

        switch action {
        case "tap":
            try executeTap(step: step, in: app)
        case "doubleTap":
            try executeDoubleTap(step: step, in: app)
        case "longPress":
            try executeLongPress(step: step, in: app)
        case "input":
            try executeInput(step: step, in: app)
        case "typeText":
            try executeTypeText(step: step, in: app)
        case "clear":
            try executeClear(step: step, in: app)
        case "scroll":
            try executeScroll(step: step, in: app)
        case "scrollUntilVisible":
            try executeScrollUntilVisible(step: step, in: app)
        case "swipe":
            try executeSwipe(step: step, in: app)
        case "waitFor":
            try executeWaitFor(step: step, in: app)
        case "waitForAny":
            try executeWaitForAny(step: step, in: app)
        case "wait":
            try executeWait(step: step)
        case "back":
            try executeBack(in: app)
        case "hideKeyboard":
            try executeHideKeyboard(in: app)
        case "screenshot":
            try executeScreenshot(step: step, in: app)
        case "alertTap":
            try executeAlertTap(step: step, in: app)
        case "selectOption":
            try executeSelectOption(step: step, in: app)
        case "tapItem":
            try executeTapItem(step: step, in: app)
        case "moveItem":
            try executeMoveItem(step: step, in: app)
        case "selectTab":
            try executeSelectTab(step: step, in: app)
        case "readText":
            try executeReadText(step: step, in: app)
        case "setSliderValue":
            try executeSetSliderValue(step: step, in: app)
        case "setLocation":
            try executeSetLocation(step: step)
        case "setViewport":
            // Permanently web-only: the viewport is not drivable on iOS (a
            // running app cannot be freely resized), so this is a documented
            // no-op instead of an unknown-action throw. Asserts that depend on
            // the swept size must self-gate with a matching `when.responsive`
            // so they skip cleanly instead of running at the device's fixed size.
            print("Warning: 'setViewport' is a no-op on the iOS driver (device size is fixed); gate dependent asserts with when.responsive")
        case "emitHook":
            // Permanently web-only: emitHook drives a browser-side hook
            // (window.__jsonuiTestHooks); there is no equivalent injection
            // channel into a native app. Gate dependent steps/asserts with
            // when.platform: web.
            print("Warning: 'emitHook' is a no-op on the iOS driver (browser-side hooks do not exist); gate dependent steps with when.platform")
        case "setOrientation":
            try executeSetOrientation(step: step)
        case "addMedia":
            try executeAddMedia(step: step, in: app)
        case "repeat", "retry":
            throw ActionError.actionFailed(action: action, reason: "'\(action)' is a control step handled by the test runner")
        default:
            throw ActionError.unknownAction(action: action)
        }
    }

    public func execute(flowStep: FlowTestStep, in app: XCUIApplication) throws {
        guard flowStep.action != nil else {
            throw ActionError.unknownAction(action: "nil")
        }
        try execute(step: flowStep.toTestStep(), in: app)
    }

    // MARK: - Action Implementations

    private func executeTap(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "tap", parameter: "id")
        }

        let element = try findTappableElement(id: id, step: step, in: app)

        // If text is specified, tap on the specific text portion within the element
        if let targetText = step.text {
            try tapTextPortion(element: element, targetText: targetText, fullText: element.label)
            return
        }

        if step.retryTapIfNoChange == true {
            // Ghost-tap mitigation: re-tap once if the hierarchy did not change
            let before = app.debugDescription
            try tapResolvingHittability(element, id: id, action: "tap", in: app)
            Thread.sleep(forTimeInterval: 0.5)
            if app.debugDescription == before {
                try tapResolvingHittability(element, id: id, action: "tap", in: app)
            }
        } else {
            try tapResolvingHittability(element, id: id, action: "tap", in: app)
        }
    }

    /// Let a just-scrolled target come to rest before the next step reads it.
    ///
    /// A leg stops the moment the target reports on-screen, which can be
    /// mid-deceleration: measured 2026-09-04, a tap immediately after a
    /// successful leg read the element at its PRE-scroll position (y=1155 on
    /// an 874pt window) even though the same leg, given a moment, settled it
    /// at y=474 and hittable. Poll for hittability, briefly and without
    /// failing: this is a settle, not a gate — whatever the state at the
    /// deadline, the step continues and the caller decides.
    ///
    /// A leg now only reports success once the target is hittable, so this
    /// waits on the other half of "at rest": the frame must stop moving.
    /// Hittability is not the exit here — a decelerating element can be
    /// hittable and still slide out from under the tap.
    private func settleAfterScroll(id: String, within: String?, in app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(2.0)
        var previousFrame: CGRect?
        while Date() < deadline {
            let element = findElementQuery(id: id, within: within, in: app)
            guard element.exists else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                continue
            }
            let frame = element.frame
            if let previousFrame, previousFrame == frame { return }
            previousFrame = frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    /// The navigation bar in front, or nil. Its frame only: what is in the bar
    /// is not this question (TopBarCover).
    private func navigationBarFrame(in app: XCUIApplication) -> CGRect? {
        let bar = app.navigationBars.firstMatch
        return bar.exists ? bar.frame : nil
    }

    /// Whether a scroll container holds `id`, and the innermost one's frame.
    private func enclosingScroller(id: String, in app: XCUIApplication) -> CGRect? {
        guard let located = ViewportVisibility.locate(id: id, in: app), located.clips.count > 1 else { return nil }
        return located.clips.last
    }

    /// Slow drags with no momentum until the target's centre is in the band a
    /// finger can press, read again after each. Used when its position is
    /// known, because a swipe can only guess how far it will carry. Returns
    /// whether it is there at the end; false moves nothing further and fails
    /// nothing, the caller decides.
    @discardableResult
    private func aimIntoBand(_ element: XCUIElement, id: String, in app: XCUIApplication, drags: Int = 4) -> Bool {
        for _ in 0..<drags {
            guard element.exists, VisibleFrame.hasArea(element.frame),
                  let scroller = enclosingScroller(id: id, in: app) else { return false }
            let band = TopBarCover.band(bar: navigationBarFrame(in: app), scroller: scroller,
                                        keyboard: visibleKeyboardFrame(in: app), window: app.frame)
            let before = element.frame
            guard let drag = TopBarCover.drag(for: before, in: band) else {
                return before.midY >= band.minY && before.midY <= band.maxY
            }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: band.midX, dy: drag.from))
            let end = origin.withOffset(CGVector(dx: band.midX, dy: drag.to))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            if element.frame == before { return false }
        }
        guard let scroller = enclosingScroller(id: id, in: app) else { return false }
        let band = TopBarCover.band(bar: navigationBarFrame(in: app), scroller: scroller,
                                    keyboard: visibleKeyboardFrame(in: app), window: app.frame)
        let midY = element.frame.midY
        return midY >= band.minY && midY <= band.maxY
    }

    /// Before a tap of any kind: a target at rest under the navigation bar is
    /// brought clear, because the tap would land on the bar and press nothing,
    /// and XCTest would call it done (TopBarCover). It is said on stderr, and
    /// nothing is pressed twice. When it cannot be brought clear (content laid
    /// under the bar on purpose stays there) the tap goes where it always did,
    /// and that is said too.
    private func bringClearOfNavigationBar(_ element: XCUIElement, id: String, action: String, in app: XCUIApplication) {
        guard element.exists, let bar = navigationBarFrame(in: app) else { return }
        let frame = element.frame
        guard TopBarCover.covers(frame, bar: bar, inScroller: true),
              enclosingScroller(id: id, in: app) != nil else { return }
        if aimIntoBand(element, id: id, in: app) {
            note("\(action) '\(id)': its frame \(frame) was under the navigation bar \(bar), where a tap presses the bar — "
                + "scrolled clear first, now \(element.frame)")
        } else {
            note("\(action) '\(id)': ⚠️ its frame \(element.frame) is under the navigation bar \(bar) and did not scroll clear — "
                + "tapping it anyway; if nothing responds, this is why")
        }
    }

    /// Tap an element findTappableElement accepted. Acceptance is by
    /// existence and a non-empty frame, but `XCUIElement.tap()` demands
    /// `isHittable`, and XCTest answers false for elements it does see:
    /// remote-process UI (PHPicker thumbnails on iOS 26.4 — exists, frame
    /// on screen, not hittable, measured 2026-09-03) and iPad keyboard keys
    /// (measured 2026-07-21). Both are real rects a finger can reach, so the
    /// route is decided from what XCTest reports (TapRouting, unit-tested)
    /// and a frame-center coordinate tap replaces the element tap when
    /// hittability is broken. The switch is announced on stderr — a step
    /// that went green through another route must say so — and a refusal
    /// carries isHittable and the frame, which is what the old "not
    /// hittable" failure never said. The keyboard path shares the decision.
    @discardableResult
    private func tapResolvingHittability(
        _ element: XCUIElement, id: String, action: String, in app: XCUIApplication
    ) throws -> TapRoute {
        // A keyboard that is still settling after typing can come back over
        // the target between this read and the tap; read it once it is still.
        settleKeyboardAfterTyping(in: app)
        bringClearOfNavigationBar(element, id: id, action: action, in: app)
        var hittable = element.isHittable
        var frame = element.frame
        var route = TapRouting.route(isHittable: hittable, frame: frame, appFrame: app.frame,
                                     keyboard: visibleKeyboardFrame(in: app))
        if route == .underKeyboard, isKeyboardKey(id: id, in: app) {
            // The target is itself a key: aiming inside the keyboard is right.
            route = .frameCenter
        }
        if route == .underKeyboard {
            // A coordinate tap here types a key into the focused field and
            // presses nothing (measured 2026-10-15: one more character in a
            // password field, the sign-in button never pressed). Put the
            // keyboard away and decide again — without Return, which would
            // run the field's submit right before a tap that is usually the
            // same submit.
            let keyboardFrame = visibleKeyboardFrame(in: app).map { "\($0)" } ?? "(gone)"
            note("\(action) '\(id)': exists but isHittable == false and its frame center is inside the on-screen keyboard "
                + "(frame \(frame), keyboard \(keyboardFrame)) — putting the keyboard away first "
                + "(dismiss key / accessory Done / drag; never Return)")
            switch try dismissKeyboard(in: app, action: action, allowReturn: false) {
            case .dismissed(let path):
                note("\(action) '\(id)': " + path.note)
            case .notDismissed:
                throw ActionError.actionFailed(
                    action: action,
                    reason: "keyboard covers '\(id)' — hideKeyboard (which may press Return) or scroll it clear first"
                )
            }
            hittable = element.isHittable
            frame = element.frame
            route = TapRouting.route(isHittable: hittable, frame: frame, appFrame: app.frame,
                                     keyboard: visibleKeyboardFrame(in: app))
        }
        switch route {
        case .underKeyboard:
            // The keyboard was put away and is back over the target.
            throw ActionError.actionFailed(
                action: action,
                reason: "keyboard covers '\(id)' — hideKeyboard (which may press Return) or scroll it clear first"
            )
        case .element:
            element.tap()
        case .frameCenter:
            note("\(action) '\(id)': exists but isHittable == false (frame \(frame)) — tapping the frame center instead of the element")
            // A coordinate tap lands on whatever is drawn at that coordinate.
            // This branch exists for remote-process UI (a photo picker, an
            // iPad keyboard key) where hittability is misreported and the
            // element really is there — but the same branch is taken when the
            // element is covered, and then the tap goes to the cover. That is
            // measured, not theorised: a covered target under a bar opened
            // another screen (1.9.4), and a probe reproduced it under 1.9.9.
            //
            // Which one is in front cannot be asked — XCUITest publishes no
            // z-order, and no per-element owning process either (checked: 23
            // public XCUIAutomation headers expose neither, so the pid in
            // XCTest's own failure text is diagnostics about the query input,
            // not an attribute a driver can read). What CAN be asked is
            // whether anything else is at that point at all, and an empty
            // answer rules the covered case out.
            //
            // It warns rather than refuses: refusing would break the shapes
            // this branch exists for whenever a harmless rect overlaps.
            if let others = elementsAtHitPoint(of: element, id: id, in: app), !others.isEmpty {
                let listed = others
                    .sorted { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                    .prefix(ScrollDiagnosis.atPointListLimit)
                    .map { "\($0.label) \($0.frame)" }
                    .joined(separator: ", ")
                note("\(action) '\(id)': ⚠️ \(others.count) other element(s) have that coordinate "
                    + "inside their frame, smallest first: \(listed) — a coordinate tap lands on "
                    + "whatever is drawn there, and which of these is in front is not available "
                    + "(no z-order). If the wrong thing responds, this is why")
            }
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        case .offscreen, .noFrame:
            // No coordinate worth aiming at — but XCUIElement.tap() resolves
            // an element by scrolling it into view first, and that recovery
            // is real: until 1.9.2 every tap went through it, and refusing
            // here turned a passing consumer flow red (measured 2026-09-04 on
            // a section 281pt below the viewport; 1.9.2 green, 1.9.3 red).
            // So attempt it, exactly as 1.9.2 did. A tap XCTest cannot
            // resolve fails as its own recorded issue ("not hittable") rather
            // than a Swift error this driver could catch, which is why the
            // measurement goes to stderr BEFORE the attempt instead of into a
            // thrown message after it.
            let why = route == .noFrame
                ? "has no frame (\(frame))"
                : "its frame \(frame) has its center outside the app window \(app.frame)"
            note("\(action) '\(id)': exists but isHittable == false and \(why) — no coordinate to aim at; letting XCTest resolve the element tap (it scrolls to visible)")
            element.tap()
        }
        return route
    }

    /// Whether `id` names something inside the keyboard (a key a test taps
    /// on purpose), where a coordinate inside the keyboard is the target.
    private func isKeyboardKey(id: String, in app: XCUIApplication) -> Bool {
        app.keyboards.descendants(matching: .any).matching(identifier: id).firstMatch.exists
    }

    /// Driver-side notice: the route a step took when it was not the obvious one.
    private func note(_ message: String) {
        FileHandle.standardError.write(("jsonui-test-runner: " + message + "\n").data(using: .utf8)!)
    }

    private func executeDoubleTap(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "doubleTap", parameter: "id")
        }

        let element = try findTappableElement(id: id, step: step, in: app)
        bringClearOfNavigationBar(element, id: id, action: "doubleTap", in: app)
        element.doubleTap()
    }

    private func executeLongPress(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "longPress", parameter: "id")
        }

        let element = try findTappableElement(id: id, step: step, in: app)
        // Default 800ms, not 500ms: the iOS long-press recognizer minimum
        // (SwiftUI LongPressGesture / UILongPressGestureRecognizer) is 0.5s,
        // so a press of exactly 500ms races the recognizer and fires only
        // sometimes. The press must comfortably exceed the threshold.
        let duration = TimeInterval(step.duration ?? 800) / 1000.0
        bringClearOfNavigationBar(element, id: id, action: "longPress", in: app)
        element.press(forDuration: duration)
    }

    private func executeInput(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "input", parameter: "id")
        }
        guard let value = step.value else {
            throw ActionError.missingParameter(action: "input", parameter: "value")
        }

        defer { lastTypedAt = Date() }
        let element = try findTypableElement(id: id, step: step, in: app)
        bringClearOfNavigationBar(element, id: id, action: "input", in: app)
        element.tap()
        try focusForTyping(element, action: "input", id: id, within: step.within, in: app, retap: { element.tap() })

        // `input` SETS the field value (parity with the web driver's
        // Playwright fill() and Android's setText): clear existing text first.
        // CRITICAL: element.value returns the PLACEHOLDER for an empty field,
        // so guard the clear against placeholderValue — otherwise an empty
        // field (value == placeholder) wrongly enters the clear branch, whose
        // bottom-right coordinate tap drops keyboard focus and makes the
        // following typeText fail with "no keyboard focus".
        if let existing = element.value as? String,
           !existing.isEmpty,
           existing != element.placeholderValue {
            // Caret position after tap() is unspecified (TextEditor tends to
            // put it at the start): tap the bottom-right of the element to
            // move the caret to the end, then backspace through everything.
            let caretToEnd = element.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.9))
            caretToEnd.tap()
            // The re-tap here is the caret tap, not a centre tap: a centre
            // tap would put the caret mid-text and the backspaces below
            // would leave the tail behind.
            try focusForTyping(element, action: "input", id: id, within: step.within, in: app,
                               retap: { caretToEnd.tap() })
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)
            element.typeText(deleteString)
        }
        element.typeText(value)
    }

    /// Keyboard focus on the field `id` names, or on something inside it —
    /// the question `typeText` asks before it types. Its log shows the form:
    /// "Elements containing elements matching predicate 'hasKeyboardFocus
    /// == 1'", and `containing` counts the element itself (measured: 1 for a
    /// focused TextField with no focused descendant). nil when this XCTest
    /// cannot say.
    ///
    /// `hasKeyboardFocus` is not in XCTest's public headers. It is asked only
    /// when the element says it has the attribute, so an XCTest without it
    /// keeps the old behaviour instead of raising. Measured on Xcode 26.6 /
    /// iOS 26.5: 0 before the tap, 1 after, 0 after a return ends editing.
    private func keyboardFocus(of element: XCUIElement, id: String, within: String?,
                               in app: XCUIApplication) -> Bool? {
        guard element.responds(to: NSSelectorFromString("hasKeyboardFocus")) else { return nil }
        return ElementScope.query(id: id, within: within, type: element.elementType, in: app)
            .containing(NSPredicate(format: "hasKeyboardFocus == true")).count > 0
    }

    /// Wait for the tap the caller made to deliver focus, tap again if it
    /// did not, and stop with the driver's reason rather than XCTest's if it
    /// never does. See `FocusForTyping` for why a tap is not enough.
    private func focusForTyping(_ element: XCUIElement, action: String, id: String, within: String?,
                                in app: XCUIApplication, retap: () -> Void) throws {
        let policy = FocusForTyping()
        let outcome = policy.run(
            isFocused: { keyboardFocus(of: element, id: id, within: within, in: app) },
            tap: retap,
            sleep: { Thread.sleep(forTimeInterval: $0) },
            now: { Date() })
        if let note = policy.note(outcome, action: action, id: id) {
            print(note)
        }
        if let reason = policy.failureReason(outcome, id: id) {
            throw ActionError.actionFailed(action: action, reason: reason)
        }
    }

    /// Type into whatever currently holds keyboard focus — no element id.
    /// For fields that are focused but not directly targetable (e.g. an
    /// invisible code-entry TextField behind visible slots): focus is
    /// established app-side (auto-focus or a prior tap on a visible container),
    /// then this sends the characters via the keyboard. Requires the keyboard
    /// to be up; XCUIApplication.typeText throws "no keyboard focus" otherwise.
    ///
    /// ⚠️ NOT GUARDED BY `focusForTyping`, ON PURPOSE. `input` and `clear`
    /// name the field, so they can read its focus and tap it again. This
    /// action exists for the field that cannot be named — often one that is
    /// not in the accessibility tree at all — so a focus reading here would
    /// be absent exactly where the action is used, and waiting on it would
    /// slow or break the case it is for. It types as it always did.
    private func executeTypeText(step: TestStep, in app: XCUIApplication) throws {
        guard let value = step.value else {
            throw ActionError.missingParameter(action: "typeText", parameter: "value")
        }
        defer { lastTypedAt = Date() }
        app.typeText(value)
    }

    private func executeClear(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "clear", parameter: "id")
        }

        defer { lastTypedAt = Date() }
        let element = try findTypableElement(id: id, step: step, in: app)
        bringClearOfNavigationBar(element, id: id, action: "clear", in: app)
        element.tap()
        try focusForTyping(element, action: "clear", id: id, within: step.within, in: app, retap: { element.tap() })

        // Select all and delete
        if let stringValue = element.value as? String, !stringValue.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count)
            element.typeText(deleteString)
        }
    }

    private func executeScroll(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "scroll", parameter: "id")
        }
        guard let direction = step.direction else {
            throw ActionError.missingParameter(action: "scroll", parameter: "direction")
        }

        let element = try findElement(id: id, step: step, in: app)

        switch direction {
        case "up":
            element.swipeDown()
        case "down":
            element.swipeUp()
        case "left":
            element.swipeRight()
        case "right":
            element.swipeLeft()
        default:
            throw ActionError.actionFailed(action: "scroll", reason: "Invalid direction: \(direction)")
        }
    }

    private func executeScrollUntilVisible(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "scrollUntilVisible", parameter: "id")
        }
        let direction = step.direction ?? "down"
        let timeout = step.timeoutInterval(default: 20.0)

        // Hittable, not merely present and not merely on screen: see
        // ScrollVisibility. `exists && !frame.isEmpty` accepted an element
        // hundreds of points below the viewport (no swipe at all), and
        // "intersects the window" accepted one sitting under a bottom fixed
        // bar (swiped, then tapped the bar).
        var legAxisIsVertical = true
        func targetVisible() -> Bool {
            let element = findElementQuery(id: id, within: step.within, in: app)
            return element.exists && ScrollVisibility.canStopScrolling(isHittable: element.isHittable)
                && VisibleFrame.hasArea(element.frame)
                && !(TopBarCover.covers(element.frame, bar: navigationBarFrame(in: app), inScroller: true)
                    && enclosingScroller(id: id, in: app) != nil)
        }

        // A swipe carries on after the finger lifts, and a narrow screen (a
        // keyboard up) has less room than one swipe travels: the read right
        // after it is of a target still moving, and where it stops may be
        // past the band. So read it once it is still, and when its position
        // is known, drag it the rest of the way instead of swiping again.
        func cameToRest() -> Bool {
            let element = findElementQuery(id: id, within: step.within, in: app)
            guard element.exists else { return targetVisible() }
            settleAfterScroll(id: id, within: step.within, in: app)
            if targetVisible() { return true }
            if legAxisIsVertical { aimIntoBand(element, id: id, in: app) }
            return targetVisible()
        }

        // What the old rule accepted. Tightening the STOP condition must not
        // tighten the FAILURE condition: a step that used to end in silent
        // success still ends in success, it just tries to scroll first. So
        // this is the last word before throwing, never a reason to skip the
        // scrolling.
        func targetPresentWithAFrame() -> Bool {
            let element = findElementQuery(id: id, within: step.within, in: app)
            return element.exists && VisibleFrame.hasArea(element.frame)
        }

        if targetVisible() {
            return
        }

        // Resolve the scrollable container: explicit id, else the first scroll view,
        // else the whole app as a swipe surface.
        let scroller: XCUIElement
        if let containerId = step.container {
            scroller = findElementQuery(id: containerId, in: app)
        } else if app.scrollViews.firstMatch.exists {
            scroller = app.scrollViews.firstMatch
        } else {
            scroller = app
        }

        // `direction` is the FIRST direction to search, not a constraint: when
        // the primary sweep reaches the end of content without a hit, the
        // search continues in the OPPOSITE direction to the other end. The
        // target can legitimately sit on the far side of the starting offset
        // (measured on a tablet 2-column page: a tall section left partially
        // visible at the viewport top made an "scroll up until visible" reset
        // step a correct no-op, and a down-only search then ran to the bottom
        // while the target sat just above the viewport).
        func searchLeg(_ legDirection: String, deadline: Date) throws -> Bool {
            legAxisIsVertical = legDirection == "up" || legDirection == "down"
            var previousSnapshot = ""
            var unchangedCount = 0

            while Date() < deadline {
                switch legDirection {
                case "up": scroller.swipeDown()
                case "down": scroller.swipeUp()
                case "left": scroller.swipeRight()
                case "right": scroller.swipeLeft()
                default:
                    throw ActionError.actionFailed(action: "scrollUntilVisible", reason: "Invalid direction: \(legDirection)")
                }

                if cameToRest() {
                    return true
                }

                // End-reached detection: two consecutive scrolls with no hierarchy change
                let snapshot = app.debugDescription
                if snapshot == previousSnapshot {
                    unchangedCount += 1
                    if unchangedCount >= 1 {
                        return false
                    }
                } else {
                    unchangedCount = 0
                }
                previousSnapshot = snapshot
            }
            return targetVisible()
        }

        if try searchLeg(direction, deadline: Date().addingTimeInterval(timeout)) {
            settleAfterScroll(id: id, within: step.within, in: app)
            return
        }
        // Reverse leg: grant it a real budget even when the primary leg burned
        // the step timeout (bounded: at most one extra half-timeout).
        let reverse: String
        switch direction {
        case "down": reverse = "up"
        case "up": reverse = "down"
        case "left": reverse = "right"
        case "right": reverse = "left"
        default: reverse = "up"
        }
        if try searchLeg(reverse, deadline: Date().addingTimeInterval(max(timeout / 2, 6.0))) {
            settleAfterScroll(id: id, within: step.within, in: app)
            return
        }
        // Both ends reached without bringing it on screen. If it is present
        // with a frame, this is exactly what the pre-1.9.4 rule called
        // success — keep calling it success and let the following step (a
        // tap resolves by scrolling to visible) work as it did, but say on
        // stderr that the scroll did not achieve it.
        if targetPresentWithAFrame() {
            let element = findElementQuery(id: id, within: step.within, in: app)
            // Observation, then guesses labelled as guesses, and the one
            // bit that says which guesses apply (ScrollDiagnosis).
            let viewport: CGRect? = (scroller == app) ? nil : scroller.frame
            let label = step.container.map { "container '\($0)'" }
                ?? (viewport == nil ? "no container" : "first scroll view")
            note(ScrollDiagnosis.message(id: id, element: element.frame,
                                         viewport: viewport, viewportLabel: label,
                                         appWindow: app.frame,
                                         atHitPoint: elementsAtHitPoint(of: element, id: id, in: app),
                                         keyboard: visibleKeyboardFrame(in: app)))
            return
        }
        if let within = step.within {
            let look = ElementScope.look(id: id, within: within, in: app)
            throw ActionError.actionFailed(
                action: "scrollUntilVisible",
                reason: (ElementScope.reason(look, id: id, within: within) ?? "'\(id)' within '\(within)' not visible")
                    + " after scrolling to both ends"
            )
        }
        throw ActionError.actionFailed(
            action: "scrollUntilVisible",
            reason: "Element '\(id)' not found after scrolling to both ends"
        )
    }

    private func executeReadText(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "readText", parameter: "id")
        }
        guard let variable = step.variable else {
            throw ActionError.missingParameter(action: "readText", parameter: "variable")
        }
        let element = try findElement(id: id, step: step, in: app)
        let text: String
        if let valueText = element.value as? String, !valueText.isEmpty {
            text = valueText
        } else {
            text = element.label
        }
        variables.set(variable, to: text)
    }

    /// Put a slider at `value` (its own units) the way a finger does: XCUITest
    /// cannot set a slider's value, and `adjust(toNormalizedSliderPosition:)`
    /// lands far off (SliderPlan). The bounds come from `range`, else from
    /// the slider moved to both ends; a value outside them or off the declared
    /// step grid is refused before the value is placed. The thumb is dragged
    /// (SliderPlan.nextDrag) until the value it reads is within the tolerance
    /// (half of `step`, else 0.5% of the range), at most three moves to the
    /// value. Where it landed goes into the case's warnings, passed or failed.
    private func executeSetSliderValue(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "setSliderValue", parameter: "id")
        }
        guard let text = step.value, let value = Double(text) else {
            throw ActionError.missingParameter(action: "setSliderValue", parameter: "value (a number)")
        }
        let slider = try findSlider(id: id, step: step, in: app)

        func reading() -> SliderPlan.Reading? {
            (slider.value as? String).flatMap(SliderPlan.parse)
        }
        let lo: Double, hi: Double
        if let range = step.range {
            guard range.count == 2, range[0] < range[1] else {
                throw ActionError.actionFailed(action: "setSliderValue",
                    reason: "'\(id)': range must be [minimum, maximum], got \(range.map(SliderPlan.format))")
            }
            (lo, hi) = (range[0], range[1])
        } else {
            // The ends read exactly when the thumb comes from afar (measured):
            // the middle first, so neither end is a short move.
            slider.adjust(toNormalizedSliderPosition: 0.5)
            slider.adjust(toNormalizedSliderPosition: 1)
            let top = reading()
            slider.adjust(toNormalizedSliderPosition: 0)
            let bottom = reading()
            guard case .number(let b)? = bottom, case .number(let t)? = top, b < t else {
                let shown = (slider.value as? String) ?? "nothing"
                throw ActionError.actionFailed(action: "setSliderValue",
                    reason: "'\(id)' reports its value as \(shown), which does not give its bounds"
                        + " (iOS shows 0...1 and 0...100 sliders as a percentage): give range")
            }
            (lo, hi) = (b, t)
        }
        if let refusal = SliderPlan.refusal(id: id, value: value, min: lo, max: hi, step: step.step) {
            throw ActionError.actionFailed(action: "setSliderValue", reason: refusal)
        }
        let tolerance = SliderPlan.tolerance(min: lo, max: hi, step: step.step)
        func current() throws -> Double {
            guard let r = reading(), let v = SliderPlan.value(of: r, min: lo, max: hi) else {
                throw ActionError.actionFailed(action: "setSliderValue",
                    reason: "'\(id)': its value '\((slider.value as? String) ?? "")' is not a number")
            }
            return v
        }
        var now = try current()
        var moves = 0, drags = 0
        while abs(now - value) > tolerance && moves < 3 && drags < 8 {
            let frame = slider.frame
            let drag = SliderPlan.nextDrag(current: now, target: value, min: lo, max: hi,
                                           minX: frame.minX, width: frame.width, screenWidth: app.frame.width)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: drag.from, dy: frame.midY))
                .press(forDuration: 0.05,
                       thenDragTo: origin.withOffset(CGVector(dx: drag.to, dy: frame.midY)),
                       withVelocity: 150,
                       thenHoldForDuration: 0.3)
            drags += 1
            if !drag.isStepAway { moves += 1 }
            now = try current()
        }
        let landed = "setSliderValue '\(id)': landed at \(SliderPlan.format(now))"
            + " (value \(SliderPlan.format(value)), tolerance \(SliderPlan.format(tolerance)), \(drags) drag\(drags == 1 ? "" : "s"))"
        collectedWarnings.append(landed)
        if abs(now - value) > tolerance {
            throw ActionError.actionFailed(action: "setSliderValue",
                reason: "'\(id)' is at \(SliderPlan.format(now)), not within \(SliderPlan.format(tolerance))"
                    + " of \(SliderPlan.format(value)) after \(drags) drag\(drags == 1 ? "" : "s")")
        }
    }

    /// The slider with `id`: a match of type slider first, as tap steps
    /// prefer an interactive type over a mirror under the same id.
    private func findSlider(id: String, step: TestStep, in app: XCUIApplication) throws -> XCUIElement {
        let generic = try findElement(id: id, step: step, in: app)
        let typed = ElementScope.query(id: id, within: step.within, type: .slider, in: app).firstMatch
        if typed.exists { return typed }
        if generic.elementType == .slider { return generic }
        throw ActionError.actionFailed(action: "setSliderValue",
            reason: "'\(id)' is not a slider (it is \(generic.elementType.rawValue))")
    }

    private func executeSetLocation(step: TestStep) throws {
        guard let latitude = step.latitude, let longitude = step.longitude else {
            throw ActionError.missingParameter(action: "setLocation", parameter: "latitude/longitude")
        }
        #if canImport(CoreLocation)
        if #available(iOS 16.4, *) {
            let location = CLLocation(latitude: latitude, longitude: longitude)
            XCUIDevice.shared.location = XCUILocation(location: location)
        } else {
            throw ActionError.actionFailed(action: "setLocation", reason: "setLocation requires iOS 16.4 or newer")
        }
        #else
        throw ActionError.actionFailed(action: "setLocation", reason: "CoreLocation is not available")
        #endif
    }

    /// Rotate the device via XCUIDevice. "landscape" maps to landscapeLeft
    /// (home button / indicator on the right) — one deterministic pick, since
    /// the test vocabulary does not distinguish left from right.
    private func executeSetOrientation(step: TestStep) throws {
        guard let orientation = step.orientation else {
            throw ActionError.missingParameter(action: "setOrientation", parameter: "orientation")
        }
        switch orientation {
        case "portrait":
            XCUIDevice.shared.orientation = .portrait
        case "landscape":
            XCUIDevice.shared.orientation = .landscapeLeft
        default:
            throw ActionError.actionFailed(
                action: "setOrientation",
                reason: "Invalid orientation: \(orientation) (expected portrait|landscape)"
            )
        }
    }

    private func executeSwipe(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "swipe", parameter: "id")
        }
        guard let direction = step.direction else {
            throw ActionError.missingParameter(action: "swipe", parameter: "direction")
        }

        let element = try findElement(id: id, step: step, in: app)

        switch direction {
        case "up":
            element.swipeUp()
        case "down":
            element.swipeDown()
        case "left":
            element.swipeLeft()
        case "right":
            element.swipeRight()
        default:
            throw ActionError.actionFailed(action: "swipe", reason: "Invalid direction: \(direction)")
        }
    }

    private func executeWaitFor(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "waitFor", parameter: "id")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0
        let look = ElementScope.wait(id: id, within: step.within, timeout: timeout, in: app)
        if case .found = look { return }
        guard let within = step.within else {
            throw ActionError.timeout(id: id, timeout: step.timeout ?? 5000)
        }
        let containerFound: Bool
        if case .containerMissing = look { containerFound = false } else { containerFound = true }
        throw ActionError.timeoutWithin(ids: [id], within: within, containerFound: containerFound,
                                        timeout: step.timeout ?? 5000)
    }

    private func executeWaitForAny(step: TestStep, in app: XCUIApplication) throws {
        guard let ids = step.ids, !ids.isEmpty else {
            throw ActionError.missingParameter(action: "waitForAny", parameter: "ids")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0
        let startTime = Date()

        // Poll until one element exists (inside `within`, when given) or timeout
        var sawContainer = false
        while Date().timeIntervalSince(startTime) < timeout {
            for id in ids {
                switch ElementScope.look(id: id, within: step.within, in: app) {
                case .found:
                    return // Found one, success
                case .targetMissing:
                    sawContainer = true
                case .containerMissing:
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.1) // Poll every 100ms
        }

        guard let within = step.within else {
            throw ActionError.timeoutAny(ids: ids, timeout: step.timeout ?? 5000)
        }
        throw ActionError.timeoutWithin(ids: ids, within: within, containerFound: sawContainer,
                                        timeout: step.timeout ?? 5000)
    }

    private func executeWait(step: TestStep) throws {
        guard let ms = step.ms else {
            throw ActionError.missingParameter(action: "wait", parameter: "ms")
        }

        Thread.sleep(forTimeInterval: TimeInterval(ms) / 1000.0)
    }

    private func executeBack(in app: XCUIApplication) throws {
        // Try navigation bar back button first
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        if backButton.exists {
            backButton.tap()
            return
        }

        // Fallback: swipe from left edge
        let coordinate = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let targetCoordinate = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        coordinate.press(forDuration: 0.1, thenDragTo: targetCoordinate)
    }

    /// A keyboard element can EXIST while not being on screen at all: after
    /// an iPad dismiss (or with a hardware keyboard attached) the tree keeps
    /// a phantom keyboard whose frames sit below the screen bounds (measured:
    /// every key ~350pt past the bottom edge, all non-hittable). Existence is
    /// therefore the wrong signal for "keyboard is up" — intersect the
    /// keyboard frame with the app frame instead.
    /// The on-screen keyboard's frame, or nil when no keyboard is up.
    ///
    /// Visibility, not existence — see `keyboardIsVisible`: a phantom
    /// keyboard element outlives the real one with its keys ~350pt below the
    /// screen, and reporting that rect as "the keyboard is at that point"
    /// would name a cause that is not there.
    private func visibleKeyboardFrame(in app: XCUIApplication) -> CGRect? {
        guard keyboardIsVisible(in: app) else { return nil }
        return app.keyboards.firstMatch.frame
    }

    /// Elements whose frame contains the target's hit point, target excluded.
    ///
    /// Frames only. XCUITest does not publish z-order, so this cannot say
    /// which one is in front — but the message it feeds used to name "a bar
    /// that overlaps the scroll view" on a screen whose scroll container
    /// reached the window's bottom edge, leaving no room for such a bar, and
    /// a reader took that for a finding. Asking whether anything is even at
    /// the point is a different question from asking what is on top, and it
    /// is answerable.
    ///
    /// Returns nil when the scan could not be completed, so that "did not
    /// look" never renders as "looked and found nothing".
    private func elementsAtHitPoint(
        of target: XCUIElement, id: String, in app: XCUIApplication
    ) -> [ScrollDiagnosis.AtPoint]? {
        let frame = target.frame
        guard !frame.isNull, !frame.isEmpty else { return nil }
        let hitPoint = CGPoint(x: frame.midX, y: frame.midY)

        let all = app.descendants(matching: .any)
        let total = all.count
        guard total > 0, total <= ScrollDiagnosis.atPointScanCap else { return nil }

        // One snapshot per element (snapshotsBoundByIndex): an element that
        // leaves during the scan is not read, where a read of it by index
        // was recorded as a test failure. A hierarchy that changed size
        // while it was read was not scanned whole.
        let candidates = all.snapshotsBoundByIndex()
        guard candidates.count == total else { return nil }

        var found: [ScrollDiagnosis.AtPoint] = []
        for candidate in candidates {
            // Every element sharing the identifier is the target or a twin of
            // it; neither is something drawn in front of it.
            if candidate.identifier == id { continue }
            let rect = candidate.frame
            guard !rect.isNull, !rect.isEmpty, rect.contains(hitPoint) else { continue }
            let name = candidate.identifier.isEmpty
                ? "\(candidate.elementType)"
                : "\(candidate.elementType)#\(candidate.identifier)"
            found.append(ScrollDiagnosis.AtPoint(label: name, frame: rect))
        }
        return found
    }

    private func keyboardIsVisible(in app: XCUIApplication) -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return false }
        let frame = keyboard.frame
        guard !frame.isEmpty else { return false }
        return app.frame.intersects(frame)
    }

    /// Wait out the keyboard leaving and coming back after typing (see
    /// `KeyboardSettle`) before a step decides anything from it. Only after
    /// `input` / `typeText` / `clear`; anything else reads at once. A wait
    /// that ran is announced with what it settled on, and a keyboard still
    /// moving at the budget says so — the step then reads what is there.
    private func settleKeyboardAfterTyping(in app: XCUIApplication) {
        let outcome = KeyboardSettle().run(
            typedAt: lastTypedAt,
            read: {
                let keyboard = app.keyboards.firstMatch
                let visible = keyboardIsVisible(in: app)
                return KeyboardSettle.Reading(visible: visible, frame: visible ? keyboard.frame : .zero)
            },
            sleep: { RunLoop.current.run(until: Date().addingTimeInterval($0)) },
            now: { Date() })
        switch outcome {
        case .notAfterTyping:
            break
        case .settled(let visible, let waited):
            if waited >= 0.05 {
                note(String(format: "keyboard settled after typing (%.1fs): %@", waited,
                            visible ? "up" : "not visible"))
            }
        case .budgetSpent(let visible):
            note("keyboard still moving after typing at the \(KeyboardSettle().budget)s budget; reading it as "
                + (visible ? "up" : "not visible"))
        }
        // One wait per typing: the next step reads at once.
        lastTypedAt = nil
    }

    /// Polls until the keyboard leaves the screen (or the timeout lapses).
    /// Dismissal is judged by visibility, not existence — a phantom keyboard
    /// element may outlive the on-screen keyboard indefinitely.
    private func waitForKeyboardDismiss(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if !keyboardIsVisible(in: app) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return !keyboardIsVisible(in: app)
    }

    private func executeHideKeyboard(in app: XCUIApplication) throws {
        // Read the keyboard only once it has stopped moving after typing —
        // see `settleKeyboardAfterTyping`. Read at once, this step saw the
        // gap in a keyboard that went away and came back, reported "nothing
        // to do", and the keyboard returned over the next step's target.
        settleKeyboardAfterTyping(in: app)

        // No-op when no keyboard is on screen — the action is a precondition
        // normalizer, not an assertion. (Existence alone is not enough; see
        // keyboardIsVisible.)
        guard keyboardIsVisible(in: app) else {
            note(HideKeyboardPath.notVisible.note)
            return
        }

        switch try dismissKeyboard(in: app, action: "hideKeyboard", allowReturn: true) {
        case .dismissed(let path):
            note(path.note)
        case .notDismissed(let returnRefusal):
            throw ActionError.actionFailed(
                action: "hideKeyboard",
                reason: "Keyboard still visible after dismiss key / accessory Done / interactive scroll-dismiss / Return attempts"
                    + (returnRefusal.map { " (Return: \($0))" } ?? "")
            )
        }
    }

    /// How the ladder ended when it did not throw.
    private enum KeyboardLadderOutcome {
        case dismissed(HideKeyboardPath)
        /// Every rung was tried; the Return rung's refusal, when it refused.
        case notDismissed(returnRefusal: String?)
    }

    /// The rungs that put the keyboard away, in the order `hideKeyboard` has
    /// always tried them, with Return as the last one and only for the
    /// caller that may press it (see `ReturnKeyDismiss`: `tap` may not).
    /// Throws only when the drag took a presented context with it.
    private func dismissKeyboard(
        in app: XCUIApplication, action: String, allowReturn: Bool
    ) throws -> KeyboardLadderOutcome {
        // 1. An explicit dismiss key when the keyboard has one (iPad).
        //
        //    iPad keyboard keys are UIAccessibilityElementKBKey elements;
        //    XCTest computes Button from legacy attributes vs Key from the
        //    modern attribute ("Automation type mismatch" runtime issue) and
        //    isHittable resolves to false for EVERY key — dismiss included —
        //    even though the key is visible and its frame is valid (measured
        //    on iPad Pro 13-inch / iOS 26.4, text keyboard and number pad).
        //    So existence gates the attempt and a frame-center coordinate tap
        //    replaces the element tap whenever hittability is broken.
        //
        //    The dismiss key's identifier is EMPTY — the subscript matches by
        //    label, which is locale-dependent. After the known labels, fall
        //    back to the keyboard's LAST button: on every measured iPad
        //    layout the dismiss key sits bottom-right = last in index order.
        //    The fallback is pad-only — iPhone keyboards have no dismiss key,
        //    so tapping their last button would just type something; the
        //    keyboard-gone check below keeps a wrong tap from reading as
        //    success either way.
        let keyboard = app.keyboards.firstMatch
        var dismissCandidates: [XCUIElement] = ["Hide keyboard", "Dismiss", "キーボードを非表示"].map {
            keyboard.buttons[$0]
        }
        if UIDevice.current.userInterfaceIdiom == .pad,
           let lastKey = allElements(keyboard.buttons).last {
            dismissCandidates.append(lastKey)
        }
        let appFrame = app.frame
        for key in dismissCandidates {
            guard key.exists else { continue }
            // Same decision as `tap` (TapRouting): hittable -> the element,
            // broken hittability with an on-screen frame -> its center.
            switch TapRouting.route(isHittable: key.isHittable, frame: key.frame, appFrame: appFrame) {
            case .element:
                key.tap()
            case .frameCenter, .underKeyboard:
                // `.underKeyboard` cannot come back here — no keyboard frame
                // is passed, because aiming inside it is this rung's job.
                key.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            case .offscreen, .noFrame:
                // The key's reported frame can be OFF-SCREEN garbage — the
                // keyboard tree sometimes keeps its pre-slide-in animation
                // frames (measured: every key ~350pt below the visible
                // keyboard, which is also why isHittable is false). No
                // element frame is trustworthy then, so tap the dismiss
                // key's invariant SCREEN position instead: bottom-right of
                // the app window (measured center ≈ (0.93, 0.96) on a
                // docked iPad keyboard).
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.96)).tap()
            }
            if waitForKeyboardDismiss(in: app, timeout: 0.5) {
                return .dismissed(.dismissKey)
            }
        }

        // 2. An input-accessory toolbar Done (SwiftJsonUI `doneText`).
        for label in ["Done", "完了", "閉じる", "Close"] {
            let button = app.toolbars.buttons[label]
            if button.exists, button.isHittable {
                button.tap()
                if waitForKeyboardDismiss(in: app, timeout: 0.5) {
                    return .dismissed(.accessoryDone)
                }
            }
        }

        // 3. Interactive scroll dismiss: drag from the content area down over
        //    the keyboard. SwiftUI ScrollView's default scrollDismissesKeyboard
        //    (.automatic) is interactive on iPhone, so this works without app
        //    cooperation — including number-pad, which has no return key.
        //
        //    Strategies 1 and 2 tap a specific control, so they can only do
        //    what they aimed at. This one acts on raw coordinates and hits
        //    whatever is underneath: inside a presented sheet the same drag
        //    IS the system's sheet-dismiss gesture, and the keyboard goes
        //    away because the sheet did (measured 2026-09-02 / 09-04, four
        //    sites). Read the context on both sides of the drag so the two
        //    outcomes stop sharing a predicate.
        let before = presentedContext(in: app)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        start.press(forDuration: 0.05, thenDragTo: end)

        let keyboardGone = waitForKeyboardDismiss(in: app, timeout: 1.0)
        let after = presentedContext(in: app)
        switch KeyboardDismissSafety.verdict(
            keyboardGone: keyboardGone,
            before: before,
            after: after
        ) {
        case .dismissed:
            return .dismissed(.drag(
                sheets: after.sheetCount,
                fields: after.editableIdentifiers.count
            ))
        case .contextLost(let what):
            throw ActionError.actionFailed(
                action: action,
                reason: what
                    + ". The interactive scroll-dismiss drag acts on screen coordinates, and inside a "
                    + "presented sheet it is the sheet-dismiss gesture. Dismiss the keyboard with a "
                    + "control inside the sheet (an accessory Done), or gate the step to the platform "
                    + "that needs it."
            )
        case .notDismissed:
            break
        }

        // 4. Return, for the caller that may press it.
        guard allowReturn else { return .notDismissed(returnRefusal: nil) }
        return try dismissWithReturn(in: app, keyboard: keyboard)
    }

    /// The Return rung. The key is pressed only when `ReturnKeyDismiss`
    /// says so, and the focused field's value is read on both sides: a
    /// Return that changed it is a failure, whatever happened to the
    /// keyboard.
    private func dismissWithReturn(
        in app: XCUIApplication, keyboard: XCUIElement
    ) throws -> KeyboardLadderOutcome {
        let focused = focusedField(in: app)
        let labels = returnKeyLabelsPresent(on: keyboard)
        switch ReturnKeyDismiss.verdict(field: focused.kind, fieldId: focused.element?.identifier, keyLabels: labels) {
        case .refuse(let why):
            return .notDismissed(returnRefusal: why)
        case .press(let label):
            let field = focused.element
            let fieldName = field.map { $0.identifier.isEmpty ? "(no identifier)" : $0.identifier } ?? "(no identifier)"
            let before = field?.value as? String
            // The bottom-most element carrying the label (ReturnKeyDismiss.returnKeyIndex):
            // on the kana layout the first match is a top-left key, not Return.
            let query = keyboard.descendants(matching: .any)
                .matching(NSPredicate(format: "label ==[c] %@", label))
            let matches = allElements(query)
            let key = ReturnKeyDismiss.returnKeyIndex(frames: matches.map(\.frame)).map { matches[$0] }
                ?? query.firstMatch
            switch TapRouting.route(isHittable: key.isHittable, frame: key.frame, appFrame: app.frame) {
            case .element:
                key.tap()
            case .frameCenter, .underKeyboard, .offscreen, .noFrame:
                // Keys report isHittable == false on some keyboards (see the
                // dismiss-key rung); a key with no usable frame is typed as
                // the return character instead, which is the same key.
                if key.frame.isEmpty || !app.frame.contains(CGPoint(x: key.frame.midX, y: key.frame.midY)) {
                    app.typeText(XCUIKeyboardKey.return.rawValue)
                } else {
                    key.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
            }
            let gone = waitForKeyboardDismiss(in: app, timeout: 1.0)
            // The field can be gone after Return (a submit that navigated);
            // then there is no value to compare, which is not a change.
            if let field, field.exists, let after = field.value as? String, let before, after != before {
                throw ActionError.actionFailed(
                    action: "hideKeyboard",
                    reason: "pressing Return ('\(label)') to put the keyboard away changed the value of "
                        + "'\(fieldName)' from '\(before)' to '\(after)'"
                )
            }
            return gone
                ? .dismissed(.returnKey(field: fieldName))
                : .notDismissed(returnRefusal: "Return ('\(label)') was pressed and the keyboard stayed")
        }
    }

    /// The field holding keyboard focus and how Return behaves in it.
    /// `hasKeyboardFocus` is asked only where XCTest has it (see
    /// `keyboardFocus(of:id:in:)`).
    private func focusedField(in app: XCUIApplication) -> (kind: ReturnKeyDismiss.FieldKind, element: XCUIElement?) {
        guard app.responds(to: NSSelectorFromString("hasKeyboardFocus")) else { return (.unknown, nil) }
        let focus = NSPredicate(format: "hasKeyboardFocus == true")
        let multi = app.textViews.matching(focus).firstMatch
        if multi.exists { return (.multiLine, multi) }
        for query in [app.secureTextFields, app.textFields] {
            let single = query.matching(focus).firstMatch
            if single.exists { return (.singleLine, single) }
        }
        return (.unknown, nil)
    }

    /// The Return-key labels `ReturnKeyDismiss` knows that this keyboard
    /// shows. The quiet ones are asked first; the action ones only when no
    /// quiet one is there, to name what was refused.
    private func returnKeyLabelsPresent(on keyboard: XCUIElement) -> [String] {
        func present(_ labels: [String]) -> [String] {
            labels.filter {
                keyboard.descendants(matching: .any)
                    .matching(NSPredicate(format: "label ==[c] %@", $0)).firstMatch.exists
            }
        }
        let quiet = present(ReturnKeyDismiss.quietLabels)
        return quiet.isEmpty ? present(ReturnKeyDismiss.actionLabels) : quiet
    }

    /// The two cheap readings `hideKeyboard` compares across its untargeted
    /// drag. Identifiers come from existence, not hittability — an element
    /// scrolled out of the viewport still exists, so existence does not move
    /// when the keyboard merely retracts.
    private func presentedContext(in app: XCUIApplication) -> PresentedContext {
        let sheets = allElements(app.sheets)
        let fields = allElements(app.textFields)
            + allElements(app.textViews)
            + allElements(app.secureTextFields)
        return PresentedContext(
            sheetCount: sheets.count,
            sheetIdentifier: sheets.first?.identifier,
            editableIdentifiers: fields.map { $0.identifier }.filter { !$0.isEmpty }
        )
    }

    private func executeScreenshot(step: TestStep, in app: XCUIApplication) throws {
        guard let name = step.name else {
            throw ActionError.missingParameter(action: "screenshot", parameter: "name")
        }

        // Save the screenshot PNG to a screenshots directory under the temp dir.
        // (Failure/checkpoint screenshots are attached as XCTAttachment by the runner;
        // this explicit action persists a named capture that survives outside a test.)
        let screenshot = app.screenshot()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jsonui-screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).png")
        try screenshot.pngRepresentation.write(to: url)

        // Also hand the capture to the runner so it lands in the xcresult
        // (collected later by `jsonui-test artifacts pull`).
        screenshotAttachmentHandler?(name, screenshot)
    }

    private func executeAlertTap(step: TestStep, in app: XCUIApplication) throws {
        guard let buttonText = step.button else {
            throw ActionError.missingParameter(action: "alertTap", parameter: "button")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0

        // SpringBoard owns system prompts (Save Password?, permission dialogs).
        // They cover the app but never appear in the app's element tree, so
        // sweep both processes. addUIInterruptionMonitor does not reliably
        // fire for these prompts on current iOS.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let providers = [app, springboard]

        var sawAlert = false
        var sawButtonNotHittable = false
        // Kept to the deadline, not thrown at once: two alerts crossing over
        // can show the name twice for a moment.
        var sawDifferentButtons: Int?
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for provider in providers {
                for container in [provider.alerts.firstMatch, provider.sheets.firstMatch] {
                    guard container.exists else { continue }
                    sawAlert = true
                    switch container.buttons.pickButton(buttonText) {
                    case .absent:
                        break
                    case .button(let button):
                        if try confirmDismissTap(button, label: buttonText, deadline: deadline) { return }
                        sawButtonNotHittable = true
                    case .different(let count):
                        sawDifferentButtons = count
                    }
                }
            }

            // The Save Password sheet exposes its buttons directly under
            // SpringBoard on some iOS versions, outside alerts/sheets queries.
            switch springboard.buttons.pickButton(buttonText) {
            case .absent:
                break
            case .button(let systemButton):
                if try confirmDismissTap(systemButton, label: buttonText, deadline: deadline) { return }
                sawButtonNotHittable = true
            case .different(let count):
                sawDifferentButtons = count
            }

            // Keyboard-area system overlays (the "Use Strong Password?" sheet)
            // render INSIDE the app's own tree — a separate window over the
            // keyboard area, never under alerts/sheets and not owned by
            // SpringBoard (probed empirically). An UNCONDITIONAL app.buttons
            // sweep by label is wrong (test-ios-alerttap-app-buttons-scan-hits-
            // main-window-chrome): on overlay-free runs it taps a toolbar close
            // whose SF-Symbol a11y label collides with buttonText, and even
            // with the sheet up, the label's firstMatch is that top chrome
            // button, not the sheet's X. Two probed facts make a robust target:
            //   1. Gate on the sheet actually being present via its
            //      GenerateStrongPasswordButton (stable, locale-independent id).
            //   2. The sheet's close carries the system identifier 'xmark'; the
            //      app's own toolbar close does NOT (a SwiftUI Image(systemName:
            //      "xmark") button gets the '閉じる' LABEL, not that identifier),
            //      so app.buttons["xmark"] resolves to the sheet's X — verified
            //      at the bottom (keyboard) region, dismissing the sheet while
            //      leaving the top chrome untouched. Subscript firstMatch (not
            //      allElementsBoundByIndex) is resilient to the sheet's
            //      transient snapshot.
            if app.buttons["GenerateStrongPasswordButton"].exists {
                sawAlert = true
                switch app.buttons.pickButton("xmark") {
                case .absent:
                    break
                case .button(let sheetClose):
                    if try confirmDismissTap(sheetClose, label: "xmark", deadline: deadline) { return }
                    sawButtonNotHittable = true
                case .different(let count):
                    sawDifferentButtons = count
                }
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline

        if let count = sawDifferentButtons {
            throw ActionError.actionFailed(action: "alertTap", reason: "\(count) different buttons are called '\(buttonText)', so the step does not say which to tap")
        }
        if sawButtonNotHittable {
            throw ActionError.actionFailed(action: "alertTap", reason: "Button '\(buttonText)' was found but never hittable within \(Int(timeout * 1000))ms")
        }
        if sawAlert {
            throw ActionError.actionFailed(action: "alertTap", reason: "Button '\(buttonText)' not found in alert")
        }
        throw ActionError.actionFailed(action: "alertTap", reason: "No alert appeared within \(Int(timeout * 1000))ms")
    }

    /// Tap `button` once it is hittable and wait for it to go (see
    /// `DismissTapConfirm`). true: it went. false: never hittable — the
    /// caller keeps polling. Throws when it was tapped and stayed.
    private func confirmDismissTap(_ button: XCUIElement, label: String, deadline: Date) throws -> Bool {
        // A tap that lands is given its second to work even at the deadline.
        let outcome = DismissTapConfirm().run(
            deadline: max(deadline, Date().addingTimeInterval(1.0)),
            exists: { button.exists },
            hittable: { button.isHittable },
            tap: { button.tap() },
            sleep: { RunLoop.current.run(until: Date().addingTimeInterval($0)) },
            now: { Date() })
        switch outcome {
        case .dismissed(let taps):
            if taps > 1 {
                note("alertTap '\(label)': the first \(taps - 1) tap(s) did not dismiss it (it was still appearing) — dismissed on tap \(taps)")
            }
            return true
        case .neverHittable:
            return false
        case .stayed(let taps):
            throw ActionError.actionFailed(
                action: "alertTap",
                reason: "Button '\(label)' was tapped \(taps) time(s) and is still there"
            )
        }
    }

    private func executeSelectOption(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "selectOption", parameter: "id")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0

        // Step 1: Tap the SelectBox to open the picker sheet
        let selectBox = try findElement(id: id, step: step, in: app)
        bringClearOfNavigationBar(selectBox, id: id, action: "selectOption", in: app)
        selectBox.tap()

        // Step 2: Wait for either picker, together, for one budget — and for it
        // to become hittable. See PickerSheetWait for what the two sequential
        // waits used to miss. The budget is twice the step timeout: what the
        // two waits spent before failing, so a sheet that never comes fails no
        // later than it did, and one that comes is taken as soon as it does.
        let pickerView = app.descendants(matching: .any).matching(identifier: "sjui_x7q_picker").firstMatch
        let datePicker = app.descendants(matching: .any).matching(identifier: "sjui_x7q_datePicker").firstMatch
        let candidates = [pickerView, datePicker]
        let budget = timeout * 2
        let wait = PickerSheetWait()
        let outcome = wait.run(
            exists: candidates.map { candidate in { candidate.exists } },
            hittable: { candidates[$0].isHittable },
            budget: budget,
            sleep: { Thread.sleep(forTimeInterval: $0) },
            now: { Date() })
        if let reason = wait.failureReason(outcome, budget: budget) {
            throw ActionError.actionFailed(action: "selectOption", reason: reason)
        }

        // Step 3: Select the option
        if outcome == .ready(0) {
            // Normal picker (UIPickerView)
            try selectPickerValue(pickerView: pickerView, step: step, in: app)
        } else {
            // Date picker - select using ISO format value
            try selectDatePickerValue(datePicker: datePicker, step: step, in: app)
        }

        // Step 4: Tap Done button to confirm selection
        let doneButton = app.descendants(matching: .any).matching(identifier: "sjui_x7q_done").firstMatch
        if FirstLook.exists(doneButton, timeout: 2.0) {
            doneButton.tap()
        }
    }

    private func selectPickerValue(pickerView: XCUIElement, step: TestStep, in app: XCUIApplication) throws {
        // Get the picker wheels
        let pickerWheels = pickerView.pickerWheels

        if pickerWheels.count == 0 {
            throw ActionError.actionFailed(action: "selectOption", reason: "No picker wheels found in picker view")
        }

        // Precedence is the schema's: index, then value, then label — see
        // SelectOptionSelector. This executor read `label` first, so a step
        // carrying `index` plus a free-text note in `label` selected the note.
        let wheel = pickerWheels.firstMatch
        switch SelectOptionSelector.resolve(index: step.index, value: step.value, label: step.label) {
        case .index(let index):
            // SwiftJsonUI encodes items in accessibilityValue with "|||" separator
            guard let itemsString = pickerView.value as? String, !itemsString.isEmpty else {
                throw ActionError.actionFailed(action: "selectOption", reason: "Cannot get items from picker. Ensure SelectBox has items with accessibilityValue set.")
            }

            let items = itemsString.components(separatedBy: "|||")
            guard index >= 0 && index < items.count else {
                throw ActionError.actionFailed(action: "selectOption", reason: "Index \(index) out of range. Picker has \(items.count) items.")
            }
            wheel.adjust(toPickerWheelValue: items[index])

        case .value(let value):
            // A UIPickerView wheel is addressed by its displayed text; the
            // machine key and the label coincide for SelectBox items.
            wheel.adjust(toPickerWheelValue: value)

        case .label(let label):
            wheel.adjust(toPickerWheelValue: label)

        case nil:
            throw ActionError.missingParameter(action: "selectOption", parameter: "index, value, or label")
        }
    }

    private func selectDatePickerValue(datePicker: XCUIElement, step: TestStep, in app: XCUIApplication) throws {
        // Parse ISO format value: "2024-01-15", "14:30", or "2024-01-15T14:30"
        guard let value = step.value else {
            throw ActionError.missingParameter(action: "selectOption", parameter: "value (ISO format date/time)")
        }

        let pickerWheels = datePicker.pickerWheels

        if pickerWheels.count == 0 {
            throw ActionError.actionFailed(action: "selectOption", reason: "No picker wheels found in date picker")
        }

        // Detect format and parse accordingly
        if value.contains("T") {
            // DateTime format: "2024-01-15T14:30"
            let parts = value.split(separator: "T")
            if parts.count == 2 {
                try selectDateComponents(from: String(parts[0]), pickerWheels: pickerWheels)
                try selectTimeComponents(from: String(parts[1]), pickerWheels: pickerWheels)
            }
        } else if value.contains(":") {
            // Time format: "14:30"
            try selectTimeComponents(from: value, pickerWheels: pickerWheels)
        } else if value.contains("-") {
            // Date format: "2024-01-15"
            try selectDateComponents(from: value, pickerWheels: pickerWheels)
        } else {
            throw ActionError.actionFailed(action: "selectOption", reason: "Invalid date/time format: \(value). Use ISO format (e.g., '2024-01-15', '14:30', or '2024-01-15T14:30')")
        }
    }

    private func selectDateComponents(from dateString: String, pickerWheels: XCUIElementQuery) throws {
        // Parse "2024-01-15" format
        let components = dateString.split(separator: "-")
        guard components.count == 3,
              let year = Int(components[0]),
              let month = Int(components[1]),
              let day = Int(components[2]) else {
            throw ActionError.actionFailed(action: "selectOption", reason: "Invalid date format: \(dateString). Expected YYYY-MM-DD")
        }

        // iOS date picker wheel order varies by locale, but typically:
        // Japanese locale: Year, Month, Day (e.g., "2024年", "1月", "15日")
        // US locale: Month, Day, Year (e.g., "January", "15", "2024")
        // Try to find and adjust each component

        let allWheels = allElements(pickerWheels)

        for wheel in allWheels {
            guard let currentValue = wheel.value as? String else { continue }

            // Try to match year wheel
            if currentValue.contains("年") || (Int(currentValue) ?? 0) > 1900 {
                // Japanese format: "2024年" or just "2024"
                let yearValue = currentValue.contains("年") ? "\(year)年" : "\(year)"
                wheel.adjust(toPickerWheelValue: yearValue)
            }
            // Try to match month wheel
            else if currentValue.contains("月") || isMonthName(currentValue) {
                // Japanese format: "1月" or English: "January"
                if currentValue.contains("月") {
                    wheel.adjust(toPickerWheelValue: "\(month)月")
                } else {
                    // English month names
                    let monthNames = ["January", "February", "March", "April", "May", "June",
                                     "July", "August", "September", "October", "November", "December"]
                    if month >= 1 && month <= 12 {
                        wheel.adjust(toPickerWheelValue: monthNames[month - 1])
                    }
                }
            }
            // Try to match day wheel
            else if currentValue.contains("日") || (Int(currentValue) ?? 0) >= 1 && (Int(currentValue) ?? 0) <= 31 {
                // Japanese format: "15日" or just "15"
                let dayValue = currentValue.contains("日") ? "\(day)日" : "\(day)"
                wheel.adjust(toPickerWheelValue: dayValue)
            }
        }
    }

    private func selectTimeComponents(from timeString: String, pickerWheels: XCUIElementQuery) throws {
        // Parse "14:30" format
        let components = timeString.split(separator: ":")
        guard components.count >= 2,
              let hour = Int(components[0]),
              let minute = Int(components[1]) else {
            throw ActionError.actionFailed(action: "selectOption", reason: "Invalid time format: \(timeString). Expected HH:mm")
        }

        let allWheels = allElements(pickerWheels)

        for wheel in allWheels {
            guard let currentValue = wheel.value as? String else { continue }

            // Try to match hour wheel
            if currentValue.contains("時") || currentValue.contains("時") {
                wheel.adjust(toPickerWheelValue: "\(hour)時")
            }
            // Try to match minute wheel
            else if currentValue.contains("分") {
                wheel.adjust(toPickerWheelValue: "\(minute)分")
            }
            // Plain number format (e.g., "14", "30")
            else if let value = Int(currentValue.replacingOccurrences(of: " ", with: "")) {
                if value >= 0 && value <= 23 && !currentValue.contains("分") {
                    // Likely hour wheel
                    wheel.adjust(toPickerWheelValue: "\(hour)")
                } else if value >= 0 && value <= 59 {
                    // Likely minute wheel
                    wheel.adjust(toPickerWheelValue: "\(minute)")
                }
            }
        }
    }

    private func isMonthName(_ value: String) -> Bool {
        let monthNames = ["January", "February", "March", "April", "May", "June",
                         "July", "August", "September", "October", "November", "December",
                         "Jan", "Feb", "Mar", "Apr", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return monthNames.contains { value.contains($0) }
    }

    private func executeTapItem(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "tapItem", parameter: "id")
        }
        guard let index = step.index else {
            throw ActionError.missingParameter(action: "tapItem", parameter: "index")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0

        // Find the item using the generated testTag pattern: {collectionId}_item_{index}
        // With `within`, looked up inside that container (ElementScope).
        let itemId = "\(id)_item_\(index)"
        let look = ElementScope.wait(id: itemId, within: step.within, timeout: timeout, in: app)
        guard case .found(let element) = look else {
            throw scopeError(look, id: itemId, within: step.within)
        }

        bringClearOfNavigationBar(element, id: itemId, action: "tapItem", in: app)
        element.tap()
    }

    /// moveItem (schemas moveItemAction): a reorderable Collection's row pressed 1.0 s (on its handle when the step
    /// gives one), dragged slowly, held 0.5 s and released over the to row (MoveItemPlan, by the shared vectors).
    /// Nothing moves when the plan fails; the failure names the row.
    private func executeMoveItem(step: TestStep, in app: XCUIApplication) throws {
        guard let id = step.id else {
            throw ActionError.missingParameter(action: "moveItem", parameter: "id")
        }
        guard let from = step.from else {
            throw ActionError.missingParameter(action: "moveItem", parameter: "from")
        }
        guard let to = step.to else {
            throw ActionError.missingParameter(action: "moveItem", parameter: "to")
        }
        let fail = { (reason: String) -> ActionError in
            .actionFailed(action: "moveItem", reason: MoveItemPlan.sentence(reason, from: from, handle: step.handle))
        }
        if case .fail(let reason) = MoveItemPlan.plan(id: id, from: from, to: to, section: step.section ?? 0,
                                                       viewport: .zero, rows: [:]),
           reason == "same" || reason == "section" {
            throw fail(reason)
        }
        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0
        let deadline = Date().addingTimeInterval(timeout)
        var rows: [String: [CGRect]] = [:]
        for n in [from, to] {
            let address = "\(id)_item_\(n)"
            // waited for within the step's timeout; one still absent is named by the plan
            _ = ElementScope.wait(id: address, within: step.within, timeout: max(deadline.timeIntervalSinceNow, 0), in: app)
            let scope: XCUIElement = step.within.map { ElementScope.container($0, in: app) } ?? app
            let found = allElements(scope.descendants(matching: .any).matching(identifier: address))
            rows[address] = found.filter { $0.exists }.map { $0.frame }
        }
        var handle: CGRect?? = nil
        if let grip = step.handle {
            let row = app.descendants(matching: .any).matching(identifier: "\(id)_item_\(from)").firstMatch
            let element = row.descendants(matching: .any).matching(identifier: grip).firstMatch
            handle = .some(element.exists ? element.frame : nil)
        }
        let window = app.windows.firstMatch
        let viewport = window.exists ? window.frame : app.frame
        // the list that scrolls the rows: the smallest scroll view / table / collection view holding the from row
        var list: CGRect?
        if let fromFrame = rows["\(id)_item_\(from)"], fromFrame.count == 1 {
            let centre = CGPoint(x: fromFrame[0].midX, y: fromFrame[0].midY)
            let types: [XCUIElement.ElementType] = [.scrollView, .table, .collectionView]
            for type in types {
                for element in allElements(app.descendants(matching: type)) where element.exists {
                    let frame = element.frame
                    if frame.contains(centre), list.map({ frame.width * frame.height < $0.width * $0.height }) ?? true {
                        list = frame
                    }
                }
            }
        }
        // iOS reads no list offset: up is scrollable unless row 0 is wholly in the list's visible part; down unless the
        // last row found (counting up from the step's rows) is. A cut-off header or footer is not seen (the weak spot,
        // caught after the gesture by the reference row below).
        let visible = list.map { $0.intersection(viewport) } ?? viewport
        let element = { (n: Int) in app.descendants(matching: .any).matching(identifier: "\(id)_item_\(n)").firstMatch }
        let wholly = { (n: Int) -> Bool in
            let e = element(n)
            return e.exists && visible.contains(e.frame)
        }
        let canScrollUp = !wholly(0)
        var last = max(from, to)
        while last < max(from, to) + 200 && element(last + 1).exists { last += 1 }
        let canScrollDown = !wholly(last)
        // a row outside the moved range, wholly on screen: it must be where it was after the gesture
        let (lo, hi) = (min(from, to), max(from, to))
        var reference: (address: String, frame: CGRect)?
        for n in [lo - 1, hi + 1, lo - 2, hi + 2] where n >= 0 && wholly(n) {
            reference = ("\(id)_item_\(n)", element(n).frame)
            break
        }
        switch MoveItemPlan.plan(id: id, from: from, to: to, section: step.section ?? 0, viewport: viewport,
                                 rows: rows, handle: handle, list: list,
                                 canScrollUp: canScrollUp, canScrollDown: canScrollDown) {
        case .fail(let reason):
            throw fail(reason)
        case .gesture(let press, let release):
            let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let start = origin.withOffset(CGVector(dx: press.x, dy: press.y))
            let end = origin.withOffset(CGVector(dx: release.x, dy: release.y))
            start.press(forDuration: MoveItemPlan.pressSeconds, thenDragTo: end, withVelocity: .slow,
                        thenHoldForDuration: MoveItemPlan.holdSeconds)
            if let reference {
                Thread.sleep(forTimeInterval: 0.3)
                let now = app.descendants(matching: .any).matching(identifier: reference.address).firstMatch
                if let moved = MoveItemPlan.scrolled(before: reference.frame, after: now.exists ? now.frame : nil) {
                    throw ActionError.actionFailed(action: "moveItem",
                                                   reason: MoveItemPlan.scrolledSentence(reference.address, moved: moved))
                }
            }
        }
    }

    private func executeSelectTab(step: TestStep, in app: XCUIApplication) throws {
        guard let index = step.index else {
            throw ActionError.missingParameter(action: "selectTab", parameter: "index")
        }

        let timeout = TimeInterval(step.timeout ?? 5000) / 1000.0

        // For UIKit mode, use standard TabBar buttons directly
        if platform == "ios-uikit" {
            let tabBar = app.tabBars.firstMatch
            if FirstLook.exists(tabBar, timeout: timeout) {
                let buttons = tabBar.buttons
                if index < buttons.count {
                    buttons.element(boundBy: index).tap()
                    return
                }
            }
            throw ActionError.actionFailed(action: "selectTab", reason: "Tab at index \(index) not found in TabBar")
        }

        // For SwiftUI mode (default), try accessibilityIdentifier pattern first
        if let id = step.id {
            let tabId = "\(id)_tab_\(index)"
            let look = ElementScope.wait(id: tabId, within: step.within, timeout: timeout, in: app)
            if case .found(let tabElement) = look {
                tabElement.tap()
                return
            }
            // Scoped to a container: the app's tab bar is outside it, so no
            // fallback to it.
            if step.within != nil {
                throw scopeError(look, id: tabId, within: step.within)
            }
        }

        // Fallback: Use standard TabBar buttons by index (works for both SwiftUI TabView and UIKit)
        let tabBar = app.tabBars.firstMatch
        if FirstLook.exists(tabBar, timeout: timeout) {
            let buttons = tabBar.buttons
            if index < buttons.count {
                buttons.element(boundBy: index).tap()
                return
            }
        }

        let idInfo = step.id ?? "no id"
        throw ActionError.actionFailed(action: "selectTab", reason: "Tab at index \(index) not found (id: \(idInfo))")
    }

    // MARK: - Helper Methods

    /// Fast element query using accessibilityIdentifier matching, inside
    /// `within` when given (ElementScope — the one resolution every
    /// id-targeting step goes through).
    private func findElementQuery(id: String, within: String? = nil, in app: XCUIApplication) -> XCUIElement {
        // Use firstMatch for faster lookup - it returns immediately when found
        // instead of scanning the entire hierarchy
        return ElementScope.element(id: id, within: within, in: app)
    }

    /// How long a finder waits. Without `within` the fixed `defaultTimeout`,
    /// as before; with it, the step's timeout (default `defaultTimeout`) for
    /// the container and then the target.
    private func lookupTimeout(_ step: TestStep) -> TimeInterval {
        step.within == nil ? defaultTimeout : step.timeoutInterval(default: defaultTimeout)
    }

    /// The error for a lookup that found nothing: unchanged without
    /// `within`, naming the container (and the target) with it.
    private func scopeError(_ look: ElementScope.Look, id: String, within: String?) -> ActionError {
        switch look {
        case .containerMissing:
            return .containerNotFound(within: within ?? "", id: id)
        case .targetMissing, .found:
            guard let within else { return .elementNotFound(id: id) }
            return .notFoundWithin(id: id, within: within)
        }
    }

    private func findElement(id: String, step: TestStep, in app: XCUIApplication) throws -> XCUIElement {
        // Wait briefly for element to appear
        let look = ElementScope.wait(id: id, within: step.within, timeout: lookupTimeout(step), in: app)
        guard case .found(let element) = look else {
            throw scopeError(look, id: id, within: step.within)
        }
        return element
    }

    /// Element resolution for text-input actions. The generic `.any`
    /// firstMatch can resolve an identifier to a mirror StaticText (SwiftUI
    /// exposes a field's mirrored label under the same id), which cannot
    /// take keyboard focus — typeText then fails with "Neither element nor
    /// any descendant has keyboard focus". Prefer typable element types and
    /// only fall back to the generic match.
    private func findTypableElement(id: String, step: TestStep, in app: XCUIApplication) throws -> XCUIElement {
        let generic = try findElement(id: id, step: step, in: app)
        let typableTypes: [XCUIElement.ElementType] = [.textField, .secureTextField, .textView, .searchField]
        for type in typableTypes {
            let candidate = ElementScope.query(id: id, within: step.within, type: type, in: app).firstMatch
            if candidate.exists {
                return candidate
            }
        }
        return generic
    }

    /// Element resolution for tap-like actions (tap / doubleTap / longPress).
    /// The generic `.any` firstMatch can resolve an identifier to a mirror
    /// StaticText or a non-interactive wrapper under the same id — the tap
    /// then lands on an element that swallows it and the control's callback
    /// never fires. Snapshot traversal order is not stable across runs, so
    /// this surfaces as intermittent conformance failures
    /// (common/onclick__callback_fire, Toggle/onValueChange__callback_fire).
    /// Prefer interactive element types, then any hittable match, and only
    /// fall back to the generic match.
    /// Every element of a query, or none — never a raise.
    ///
    /// `allElementsBoundByIndex` does not return an empty array for a query
    /// that matches nothing: it RAISES ("Failed to get matching snapshot: No
    /// matches found"), measured 2026-09-04. Every caller here reaches for
    /// it in a situation where the match may legitimately be absent (an
    /// iPad keyboard with no button elements — the phantom-keyboard shape
    /// this file already documents — or a picker whose wheels are not
    /// exposed yet), and a raise there fails the step with XCTest's message
    /// instead of the driver's.
    private func allElements(_ query: XCUIElementQuery) -> [XCUIElement] {
        query.count > 0 ? query.allElementsBoundByIndex : []
    }

    /// The element a tap should go to, from ONE query for the identifier.
    ///
    /// Semantics unchanged (ElementPreference): an interactive type wins in
    /// a fixed order, else the first hittable match, else the plain first
    /// match. Previously each of the nine types was its own query — nine
    /// full resolutions before the fallback, 54–287ms per lookup against
    /// 4–13ms for one query (measured 2026-09-04).
    ///
    /// `matches.count` is read once and everything else indexes into it.
    /// It is also the guard: on an empty query `allElementsBoundByIndex`
    /// and `firstMatch.elementType` do not return empty or zero, they
    /// RAISE ("Failed to get matching snapshot: No matches found") — an
    /// unguarded rewrite would throw on the most common path there is, an
    /// element that is not there.
    private func findTappableElement(id: String, step: TestStep, in app: XCUIApplication) throws -> XCUIElement {
        let matches = ElementScope.query(id: id, within: step.within, in: app)
        let generic = try findElement(id: id, step: step, in: app)
        let total = matches.count
        guard total > 0 else { return generic }

        // A cheap first pass over the leading candidates. This is a bound on
        // WORK, not on where a target may live — the old per-type queries
        // asked the whole tree, and the typed search below restores that
        // reach for the only shape where it can matter.
        let candidateCount = min(total, ElementPreference.firstPassCap)
        var candidates: [XCUIElement] = []
        var index = 0
        while index < candidateCount {
            candidates.append(matches.element(boundBy: index))
            index += 1
        }

        let firstPassWinner = ElementPreference.interactiveWinner(candidates.map { $0.elementType })
        if let winner = firstPassWinner {
            return candidates[winner]
        }

        // Nine or more elements share this identifier and none of the first
        // eight is interactive: ask by type, as the pre-1.9.6 resolver did,
        // so a control sitting past the cap is still preferred over the
        // label that mirrors it. One query per type — paid only for a shape
        // that is rare and was previously the ONLY path.
        if ElementPreference.needsTypedSearch(totalMatches: total, firstPassWinner: firstPassWinner) {
            for type in ElementPreference.interactive {
                let typed = ElementScope.query(id: id, within: step.within, type: type, in: app).firstMatch
                if typed.exists { return typed }
            }
        }

        // No interactive-typed match — the first hittable one (the mirror
        // StaticText of an offscreen control is typically not hittable at
        // the control's position).
        if let hittable = candidates.first(where: { $0.exists && $0.isHittable }) {
            return hittable
        }
        return generic
    }

    /// Tap on a specific text portion within an element
    /// Calculates the approximate position of the target text and taps there
    private func tapTextPortion(element: XCUIElement, targetText: String, fullText: String) throws {
        // Preferred: SwiftUI exposes an AttributedString link range (a
        // partialAttributes onClick range renders as an app:// link) as its
        // own accessibility element whose label is the range text and whose
        // frame is the real glyph rect. Exact for centered/matchParent and
        // wrapped labels where the proportional estimate below misses
        // (test-partialattributes-subrange-tap-misses-on-centered-matchparent-label).
        let link = element.links.matching(NSPredicate(format: "label == %@", targetText)).firstMatch
        let hittableLink = link.exists && link.isHittable
        // Next: a descendant named exactly by the text, which need not take the press itself (TextTapRouting).
        let named = hittableLink ? nil
            : element.descendants(matching: .any).matching(NSPredicate(format: "label == %@", targetText)).firstMatch
        let namedFrame = (named?.exists ?? false) ? named?.frame : nil
        switch TextTapRouting.route(fullText: fullText, targetText: targetText, hittableLink: hittableLink,
                                    namedChildFrame: namedFrame) {
        case .link:
            link.tap()
            return
        case .namedChild:
            named?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return
        case .notFound:
            throw ActionError.actionFailed(action: "tap", reason: "Text '\(targetText)' not found in element label '\(fullText)'")
        case .proportional:
            break
        }
        guard let range = fullText.range(of: targetText) else {
            throw ActionError.actionFailed(action: "tap", reason: "Text '\(targetText)' not found in element label '\(fullText)'")
        }

        // Calculate the relative position of the target text within the full text
        let startIndex = fullText.distance(from: fullText.startIndex, to: range.lowerBound)
        let endIndex = fullText.distance(from: fullText.startIndex, to: range.upperBound)
        let totalLength = fullText.count

        guard totalLength > 0 else {
            element.tap()
            return
        }

        // Calculate the center position of the target text (as a ratio of the element width)
        let startRatio = CGFloat(startIndex) / CGFloat(totalLength)
        let endRatio = CGFloat(endIndex) / CGFloat(totalLength)
        let centerRatio = (startRatio + endRatio) / 2.0

        // The tap goes through a normalized offset, so the absolute point is
        // never needed; two locals computing it sat here unused and produced
        // the only two warnings this file emitted, which is exactly the noise
        // a real warning would have hidden in.
        let coordinate = element.coordinate(withNormalizedOffset: CGVector(dx: centerRatio, dy: 0.5))
        coordinate.tap()
    }

    // MARK: - addMedia (photo library seeding, simulator only)

    /// Seed media fixtures into the simulator's photo library — the iOS
    /// equivalent of the Android driver's MediaStore insert. Runs mid-flow
    /// from the runner process via PhotoKit (addOnly access). Simulator only:
    /// on a physical device the seeded assets would remain in the user's real
    /// photo library irreversibly.
    private func executeAddMedia(step: TestStep, in app: XCUIApplication) throws {
        guard let paths = step.paths, !paths.isEmpty else {
            throw ActionError.missingParameter(action: "addMedia", parameter: "paths")
        }
        #if targetEnvironment(simulator)
        try ensurePhotoAddAuthorization()
        let bundle = mediaBundle ?? Bundle(for: XCUITestActionExecutor.self)
        for path in paths {
            let url = try resolveMediaURL(path: path, bundle: bundle)
            guard let type = Self.mediaResourceType(forExtension: url.pathExtension) else {
                throw ActionError.actionFailed(action: "addMedia", reason: "unsupported file type: \(url.lastPathComponent)")
            }
            try addAsset(at: url, type: type)
        }
        #else
        throw ActionError.actionFailed(
            action: "addMedia",
            reason: "addMedia is simulator-only on iOS: seeded fixtures would stay in a real device's photo library")
        #endif
    }

    /// png/jpg/jpeg/gif seed as photos, mp4 as video — the same matrix as the
    /// Android driver; anything else is rejected.
    static func mediaResourceType(forExtension ext: String) -> PHAssetResourceType? {
        switch ext.lowercased() {
        case "png", "jpg", "jpeg", "gif": return .photo
        case "mp4": return .video
        default: return nil
        }
    }

    /// Resolve a media fixture path: absolute paths pass through; relative
    /// paths are looked up in the test bundle — as given first, then flattened
    /// to the basename (the CLI install flattens media into the bundle root,
    /// so basenames are the recommended form in test files).
    func resolveMediaURL(path: String, bundle: Bundle) throws -> URL {
        let fm = FileManager.default
        if path.hasPrefix("/") {
            guard fm.fileExists(atPath: path) else {
                throw ActionError.actionFailed(action: "addMedia", reason: "file not found: \(path)")
            }
            return URL(fileURLWithPath: path)
        }
        if let resourceURL = bundle.resourceURL {
            let basename = (path as NSString).lastPathComponent
            // As given → flattened basename (synchronized groups flatten into
            // the bundle root) → media/<basename> (the CLI installs media into
            // a media/ subdir, which folder references preserve).
            let candidates = [path, basename, "media/\(basename)"]
            for candidate in candidates {
                let url = resourceURL.appendingPathComponent(candidate)
                if fm.fileExists(atPath: url.path) {
                    return url
                }
            }
        }
        throw ActionError.actionFailed(action: "addMedia", reason: "file not found in test bundle: \(path)")
    }

    /// addOnly access, pre-granted by the CLI via `simctl privacy grant
    /// photos-add <uitest-bundle-id>.xctrunner` (the primary path — no alert
    /// appears). If the pre-grant did not run, fall back to requesting
    /// authorization and tapping the system alert.
    private func ensurePhotoAddAuthorization() throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            // Fire the request FIRST, then poll SpringBoard for the alert —
            // awaiting the completion before tapping would deadlock behind
            // the prompt.
            let sema = DispatchSemaphore(value: 0)
            var resolved: PHAuthorizationStatus = .notDetermined
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { s in
                resolved = s
                sema.signal()
            }
            tapPhotoPermissionAlert()
            if sema.wait(timeout: .now() + 15) != .timedOut {
                status = resolved
            }
        }
        guard status == .authorized || status == .limited else {
            throw ActionError.actionFailed(
                action: "addMedia",
                reason: "photo library add access is not authorized (status \(status.rawValue)) — pre-grant it with: xcrun simctl privacy <udid> grant photos-add <uitest-bundle-id>.xctrunner")
        }
    }

    /// Grant labels (en/ja) on the photos permission alert. iOS 18 shows the
    /// full-access dialog even for an addOnly request — probed 2026-07-24:
    /// アクセスを制限… / フルアクセスを許可 / 許可しない, no "Add Photos Only"
    /// button. Pre-grant is the primary path; this tap is robustness only.
    private static let photoAlertGrantLabels = [
        "Add Photos Only", "写真のみ追加",
        "Allow Full Access", "フルアクセスを許可",
        "Allow Access to All Photos", "すべての写真へのアクセスを許可",
        "Allow", "許可", "OK",
    ]

    private func tapPhotoPermissionAlert() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let alert = springboard.alerts.firstMatch
            if alert.exists, !SameButton.isAnotherServicesPrompt(alert.identifier) {
                for label in Self.photoAlertGrantLabels {
                    if case .button(let button) = alert.buttons.pickButton(label) {
                        button.tap()
                        return
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Commit one asset and wait for the library commit (probed 12–87ms per
    /// asset; the timeout is a hang guard). Note: with addOnly access the
    /// runner cannot fetch assets back, so there is no post-commit
    /// verification here — asserts belong in the picker UI / app state.
    private func addAsset(at url: URL, type: PHAssetResourceType) throws {
        let sema = DispatchSemaphore(value: 0)
        var failure: String?
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: type, fileURL: url, options: nil)
        }, completionHandler: { success, error in
            if !success {
                failure = error.map { "\($0)" } ?? "unknown error"
            }
            sema.signal()
        })
        if sema.wait(timeout: .now() + 30) == .timedOut {
            throw ActionError.actionFailed(action: "addMedia", reason: "photo library commit timed out for \(url.lastPathComponent)")
        }
        if let failure = failure {
            throw ActionError.actionFailed(action: "addMedia", reason: "could not add \(url.lastPathComponent): \(failure)")
        }
    }
}
