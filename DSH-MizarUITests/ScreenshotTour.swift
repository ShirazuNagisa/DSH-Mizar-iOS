//
//  ScreenshotTour.swift
//  DSH-MizarUITests
//
//  Walks the app through its screens and writes a picture of each.
//
//  Not a test of anything: it is how `docs/screenshots` is made, against the
//  mock host, and it is skipped unless a folder to write to is given --
//
//    TEST_RUNNER_MIZAR_SHOTS=/tmp/tour scripts/ios.sh test "iPhone 18 Pro" \
//      -only-testing:DSH-MizarUITests/ScreenshotTour
//
//  `TEST_RUNNER_` is xcodebuild's prefix for passing a variable through to the
//  test runner; the runner sees `MIZAR_SHOTS`.
//

import XCTest

final class ScreenshotTour: XCTestCase {
    private var folder: URL!
    /// This class's mock-host primary port; the table is `MockPorts`.
    private static let mockPort = MockPorts.port(for: "ScreenshotTour")
    private static let pairing = "mizar://pair?h=127.0.0.1%3A\(mockPort)&c=MOCK-CODE&n=Mock%20Mac&v=1"

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["MIZAR_SHOTS"], !path.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_MIZAR_SHOTS to a folder to write the tour to")
        }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        continueAfterFailure = true
    }

    /// A tiny box for the async mock-host helpers: URLSession's completion runs
    /// off the test thread, and the values are read after the semaphore.
    private final class ShotBox: @unchecked Sendable {
        var methods: [String: Int] = [:]
    }

    /// Zero the mock's per-method counters.
    private static func resetMockCounters() {
        _ = mockJSON("/loads?reset=1")
    }

    /// The methods the app has asked the host for since the counters were reset.
    private static func mockMethodCounts() -> [String: Int] {
        guard let json = mockJSON("/loads"),
              let methods = (json["primaryMethods"] as? [String: Any])
                ?? (json["methods"] as? [String: Any]) else { return [:] }
        return methods.compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    /// GET one mock-host endpoint and decode its JSON.
    private static func mockJSON(_ path: String) -> [String: Any]? {
        guard let url = URL(string: "http://127.0.0.1:\(mockPort)\(path)") else { return nil }
        let done = DispatchSemaphore(value: 0)
        let box = ShotBox()
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer { done.signal() }
            guard let data,
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let methods = (parsed["primaryMethods"] as? [String: Any])
                    ?? (parsed["methods"] as? [String: Any])
            else { return }
            box.methods = methods.compactMapValues { ($0 as? NSNumber)?.intValue }
        }.resume()
        _ = done.wait(timeout: .now() + 6)
        return ["methods": box.methods]
    }

    private func reset(pending: Bool) {
        let url = URL(string: "http://127.0.0.1:\(MockPorts.port(for: String(describing: Self.self)))/reset?\(pending ? "" : "pending=0")")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let done = expectation(description: "reset")
        URLSession.shared.dataTask(with: request) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 6)
    }

    private func launch(
        session: String?,
        language: String,
        pending: Bool,
        paid: Bool = false,
        extra: [String] = [],
    ) -> XCUIApplication {
        reset(pending: pending)
        let app = XCUIApplication()
        var arguments = ["-mizarPairURI", Self.pairing, "-mizarFreshStart", "-mizarSkipPermissionPrompts", "-mizarSkipLoginGate", "-mizarSkipOnboarding", "-mizarCreditsFixture",
                         "-AppleLanguages", "(\(language))"]
        if let session { arguments += ["-mizarSelectSession", session] }
        if paid { arguments.append("-mizarMockPaid") }
        arguments += extra
        app.launchArguments = arguments
        app.launch()
        let skip = app.buttons["rename.skip"]
        if skip.waitForExistence(timeout: 20) {
            // The sheet can be present before its button is hittable; a tap
            // that lands during the presentation is swallowed. Wait for the
            // button to settle, tap, and tap again if the sheet has not gone.
            settled(skip)
            skip.tap()
            if skip.waitForExistence(timeout: 2) { skip.tap() }
        }
        return app
    }

    /// Wait until something can be touched where it is drawn -- not merely
    /// exists -- so a tap does not land where a moving control used to be.
    @discardableResult
    private func settled(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        let ok = XCTWaiter().wait(for: [ready], timeout: timeout) == .completed
        Thread.sleep(forTimeInterval: 0.5)
        return ok
    }

    private func shoot(_ name: String, settle: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: settle)
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    func testTour() {
        for language in ["en", "zh-Hans"] {
            let suffix = language == "en" ? "" : "-zh"

            // The sidebar, as a launch with nothing selected shows it.
            var app = launch(session: nil, language: language, pending: true)
            _ = app.buttons["sessions.new"].waitForExistence(timeout: 20)
            // A cold launch lands on Home with the sidebar closed. The tour's
            // first picture is the sidebar, so open it the way a person does.
            if app.buttons["shell.sidebarToggle"].waitForExistence(timeout: 10) {
                app.buttons["shell.sidebarToggle"].tap()
            }
            let workspace = app.buttons["workspace./Users/you/projects/demo"]
            if settled(workspace) {
                workspace.staticTexts.element(boundBy: 0).tap()
            }
            shoot("01-sidebar\(suffix)")

            // A conversation, with the requests docked above the composer.
            app.terminate()
            app = launch(session: "first", language: language, pending: true)
            _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
            shoot("02-conversation-dock\(suffix)", settle: 2.5)

            // The sidebar out, and the conversation pushed aside as a card.
            app.buttons["shell.sidebarToggle"].tap()
            shoot("03-sidebar-card\(suffix)")
            settled(app.buttons["shell.dismissSidebar"])
            app.buttons["shell.dismissSidebar"].tap()

            // Typing tucks the requests away.
            settled(app.textViews["composer.field"])
            app.textViews["composer.field"].tap()
            app.textViews["composer.field"].typeText("Run the tests again")
            shoot("04-typing\(suffix)")
            // The tucked pill brings them back and puts the keyboard away.
            let tucked = app.buttons["interactions.tucked"]
            if settled(tucked) { tucked.tap() }

            // The question card, from the deck.
            if language == "en" {
                let next = app.buttons["interactions.next"]
                if settled(next) { next.tap() }
                shoot("05-question\(suffix)")
            }

            // The thinking strip, grown out of the model chip.
            app.buttons["composer.model"].tap()
            shoot("06-model\(suffix)")
            dismissWindow(app)

            // Home, and the settings.
            app.terminate()
            app = launch(session: nil, language: language, pending: false)
            _ = app.buttons["sessions.new"].waitForExistence(timeout: 20)
            settled(app.buttons["shell.dismissSidebar"])
            app.buttons["shell.dismissSidebar"].tap()
            shoot("07-home\(suffix)", settle: 1.6)
            app.buttons["shell.sidebarToggle"].tap()
            // Tapped until the window is up: a tap that lands while the sidebar
            // is still settling is a tap on a control that is moving.
            for _ in 0..<3 {
                settled(app.buttons["sidebar.settings"])
                app.buttons["sidebar.settings"].tap()
                if app.buttons["sidebar.settings.open"].waitForExistence(timeout: 2) {
                    app.buttons["sidebar.settings.open"].tap()
                }
                if app.buttons["settings.done"].waitForExistence(timeout: 4) { break }
            }
            shoot("08-settings\(suffix)")
            // The directory is the front page now, so the two shelves whose
            // shape matters most are captured too: the switches, and the button
            // that empties what the phone kept about the sessions.
            let notifications = app.buttons["settings.topic.notifications"]
            if settled(notifications) {
                notifications.tap()
                if app.descendants(matching: .any)["settings.notify.authorization"]
                    .waitForExistence(timeout: 6) {
                    shoot("08b-settings-notifications\(suffix)")
                    app.navigationBars.buttons.element(boundBy: 0).tap()
                }
            }
            let files = app.buttons["settings.topic.files"]
            if settled(files) {
                files.tap()
                if app.buttons["settings.sessions.rebuild"].waitForExistence(timeout: 6) {
                    shoot("08c-settings-files\(suffix)")
                }
            }
            app.terminate()
        }
    }

    /// The Live Activity as the system draws it: compact and expanded island
    /// on the Home Screen. The Lock Screen card is captured separately by
    /// locking the simulator; this test leaves the activity running for it.
    /// The drawer's session-info page and the turn index's scroll edges.
    ///
    /// The turn-index pictures are the evidence for "the same soft edge as the
    /// sidebar": `01-sidebar` in `testTour` is recorded on the same simulator, in
    /// the same run, so the two are comparable frame for frame. Top, middle and
    /// bottom are captured because an edge effect only shows in the middle of a
    /// scroll.
    func testSessionInfoAndTurnIndexTour() {
        // The long conversation (24 turns) first, then a restart so the first
        // read of the session picks it up. Four turns fill less than a window,
        // and an edge that never scrolls has no edge to photograph.
        //
        // The restart must NOT go back through `launch`: that helper resets the
        // mock, and `/reset` clears the long-reader flag -- which is exactly why
        // the first attempt photographed the four-turn fixture after asking for
        // the long one.
        let app = launch(session: "first", language: "en", pending: true)
        _ = Self.mockJSON("/reader?long=1")
        app.terminate()
        app.launchArguments = [
            "-mizarPairURI", Self.pairing, "-mizarFreshStart",
            "-mizarSkipPermissionPrompts", "-mizarSkipLoginGate", "-mizarSkipOnboarding",
            "-mizarCreditsFixture", "-AppleLanguages", "(en)",
            "-mizarSelectSession", "first",
            "-mizarOpenTurnIndex", "-mizarSidePageSessionInfo",
        ]
        app.launch()
        // The relaunch is the *first* launch of a fresh pairing, so the one-time
        // naming sheet comes up here; `launch()` normally waits it out, and this
        // path has to do the same or the sheet (with its keyboard) covers every
        // picture and swallows every gesture below.
        let skip = app.buttons["rename.skip"]
        if skip.waitForExistence(timeout: 20) {
            settled(skip)
            skip.tap()
            if skip.waitForExistence(timeout: 2) { skip.tap() }
        }
        // The mock host answers a fresh pairing on most runs and occasionally
        // does not, and a launch that lands on the welcome gate has no drawer to
        // photograph. One relaunch is what turns that from a failed tour into a
        // slower one; the assertion below still fails if both attempts land on the
        // gate, so this does not hide a real regression.
        func landedOnSessionInfo(_ app: XCUIApplication) -> Bool {
            app.descendants(matching: .any)["sessionInfo.page"].waitForExistence(timeout: 25)
        }
        if !landedOnSessionInfo(app) {
            app.terminate()
            app.launch()
        }
        XCTAssertTrue(
            landedOnSessionInfo(app),
            "the drawer did not land on the session-info page. \(app.debugDescription)",
        )
        // Let the stats read land: the cards draw real figures, not a skeleton.
        Thread.sleep(forTimeInterval: 2.5)
        shoot("10-session-info", settle: 0.8)

        // The turn index, through the control the operator uses.
        // Two segments: Turns, then Session Info. Subagents left this bar.
        let control = app.descendants(matching: .any)["side.tab.bar"]
        XCTAssertTrue(control.waitForExistence(timeout: 10), "the drawer's page control never arrived")
        XCTAssertEqual(
            control.buttons.count,
            2,
            "the side plane is Turns and Session Info. \(control.debugDescription)",
        )
        let turns = control.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Turns"))
            .firstMatch
        XCTAssertTrue(settled(turns), "there is no Turns segment")
        turns.tap()
        // `firstMatch`: the identifier is propagated to the panel's descendants,
        // so the bare query matches more than one element and a gesture needs one.
        let panel = app.descendants(matching: .any)["turnIndex.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 15), "the turn index never appeared")
        Thread.sleep(forTimeInterval: 1.5)
        shoot("11-turns-top", settle: 0.6)

        // Drag on the panel itself: the gesture lands on whatever is drawn at
        // that point, which is the timeline. Naming a scroll view by identifier
        // found the session-info page's (still mounted, off to the side, empty
        // frame), and an element nobody can see cannot be swiped.
        // The list opens at its newest turn (the bottom). A drag downward on
        // its side of the screen moves toward the older turns; the panel
        // element itself answers a swipe with the drawer's own pan, which is
        // why this is a coordinate drag rather than `panel.swipeUp()`.
        func dragThroughTurns() {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        dragThroughTurns()
        shoot("12-turns-middle", settle: 0.8)
        dragThroughTurns()
        dragThroughTurns()
        shoot("13-turns-bottom", settle: 0.8)

        // The reference implementation, on the same simulator in the same run:
        // the left sidebar's top and bottom edges. Without these two frames the
        // "same soft edge" claim is a comparison against memory instead of
        // against a picture.
        // The card behind the drawer is one big dismiss button; tapping it puts
        // the drawer away, and only then is the sidebar's own toggle reachable.
        if app.buttons["shell.dismissSidebar"].exists {
            app.buttons["shell.dismissSidebar"].tap()
        }
        if app.buttons["shell.sidebarToggle"].waitForExistence(timeout: 10) {
            app.buttons["shell.sidebarToggle"].tap()
        }
        let sessions = app.buttons["sessions.new"]
        if sessions.waitForExistence(timeout: 15) {
            shoot("20-sidebar-top", settle: 0.9)
            let sidebar = app.scrollViews.firstMatch
            if sidebar.exists {
                sidebar.swipeUp(velocity: .slow)
                shoot("21-sidebar-middle", settle: 0.8)
                sidebar.swipeUp(velocity: .fast)
                sidebar.swipeUp(velocity: .fast)
                shoot("22-sidebar-bottom", settle: 0.8)
            }
        }
    }

    func testLiveActivityTour() {
        let app = launch(session: "first", language: "en", pending: true)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        // The first poll has to land, the decision has to start an activity,
        // and ActivityKit has to publish it; five seconds covers a cold start.
        Thread.sleep(forTimeInterval: 5)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // First use asks whether DSH-Mizar may show Live Activities. The alert
        // is springboard's, not the app's, and it sits on top of the card, so
        // allow it here and again after the pull-down if it queued late.
        allowLiveActivity(in: springboard)
        shoot("LA-01-home-compact", settle: 0.4)
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035))
        island.press(forDuration: 1.2)
        Thread.sleep(forTimeInterval: 1.2)
        shoot("LA-02-expanded", settle: 0.4)

        // A tap outside collapses it again; the last picture proves the
        // expanded state did not leave the island stuck open.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        shoot("LA-03-collapsed", settle: 0.4)

        // Pull down the Lock Screen / Notification Center. The Live Activity
        // card is the light/dark surface the island cannot show: the island is
        // always the system's black, while the card takes the app's two
        // appearances.
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        Thread.sleep(forTimeInterval: 1.5)
        allowLiveActivity(in: springboard)
        shoot("LA-04-lock-screen", settle: 0.4)
        unlock(springboard)
        app.terminate()
    }

    /// The other Live Activity shape: no approval, just the running rows. The
    /// approval shape above is the tall one; this is the one the old card was
    /// designed around, and it must not clip now that the type is larger.
    func testLiveActivityRowsTour() {
        let app = launch(session: "first", language: "en", pending: false, paid: true)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 5)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        allowLiveActivity(in: springboard)
        shoot("LA-R-01-home-compact", settle: 0.4)

        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035))
        island.press(forDuration: 1.2)
        Thread.sleep(forTimeInterval: 1.2)
        shoot("LA-R-02-expanded", settle: 0.4)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)

        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        Thread.sleep(forTimeInterval: 1.5)
        allowLiveActivity(in: springboard)
        shoot("LA-R-03-lock-screen", settle: 0.4)
        unlock(springboard)
        app.terminate()
    }

    /// The Live Activity's "Allow once" button has to reach the computer.
    ///
    /// This is the one live-activity assertion in the tour: a button that looks
    /// right but never opens a socket is worse than no button. The mock's
    /// per-method counter is the proof that the intent ran and the answer
    /// arrived, which a screenshot alone cannot show.
    func testLiveActivityAllowOnceReachesHost() throws {
        // Opt-in: simulator Live Activity start timing and the two-step system
        // permission alert are not deterministic enough for the default tour.
        // Run it with
        //   TEST_RUNNER_MIZAR_TEST_LIVE_ACTIVITY_BUTTON=1.
        guard ProcessInfo.processInfo.environment["MIZAR_TEST_LIVE_ACTIVITY_BUTTON"] == "1" else {
            throw XCTSkip("set MIZAR_TEST_LIVE_ACTIVITY_BUTTON=1 to run the Live Activity button test")
        }
        let app = launch(session: "first", language: "en", pending: true, paid: true)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        // The activity is started by the app's polling path, not by the screen
        // appearing; a cold simulator can take several seconds to publish it.
        Thread.sleep(forTimeInterval: 8)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        allowLiveActivity(in: springboard)
        Self.resetMockCounters()

        // A card that has not appeared yet is retried: pull the Lock Screen
        // down, look for the button, and go back up. Three tries covers the
        // cold-start and the permission alert without turning a slow simulator
        // into a failed assertion about the product.
        var allow: XCUIElement?
        for _ in 0..<3 {
            let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
            let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            top.press(forDuration: 0.05, thenDragTo: bottom)
            Thread.sleep(forTimeInterval: 1.5)
            allowLiveActivity(in: springboard)
            let button = springboard.buttons["允许一次"]
            if button.waitForExistence(timeout: 4) {
                allow = button
                break
            }
            unlock(springboard)
            Thread.sleep(forTimeInterval: 3)
        }
        guard let allow else {
            shoot("LA-ALLOW-00-missing", settle: 0)
            print(springboard.debugDescription)
            XCTFail("the Live Activity card has no Allow once button")
            app.terminate()
            return
        }
        allow.tap()

        let deadline = Date().addingTimeInterval(20)
        var counts: [String: Int] = [:]
        repeat {
            Thread.sleep(forTimeInterval: 1)
            counts = Self.mockMethodCounts()
        } while (counts["approval.answer"] ?? 0) == 0 && Date() < deadline
        shoot("LA-ALLOW-01-after", settle: 1)
        XCTAssertGreaterThan(
            counts["approval.answer"] ?? 0,
            0,
            "tapping Allow once never sent approval.answer to the host: \(counts)",
        )
        unlock(springboard)
        app.terminate()
    }

    /// Swipe up out of the Lock Screen, so a class that runs both tours does
    /// not start its next test behind the lock screen.
    private func unlock(_ springboard: XCUIApplication) {
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        bottom.press(forDuration: 0.05, thenDragTo: top)
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Allow the system's one-time "Live Activities" permission for this app.
    /// The alert lives on springboard, so it is queried there; the exact label
    /// "允许" is the system's confirm button (the card's own are "允许一次" / "拒绝").
    private func allowLiveActivity(in springboard: XCUIApplication) {
        // The first alert offers "允许"; the follow-up that keeps the activity
        // allowed across launches offers "始终允许". Tap whichever is up, and
        // give the follow-up a moment to appear.
        for _ in 0..<2 {
            let always = springboard.buttons["始终允许"]
            if always.waitForExistence(timeout: 3) {
                always.tap()
                Thread.sleep(forTimeInterval: 0.8)
                continue
            }
            let allow = springboard.buttons["允许"]
            if allow.waitForExistence(timeout: 2) {
                allow.tap()
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
    }

    /// Put away whatever small window is out, the way a person would: a tap
    /// outside it.
    private func dismissWindow(_ app: XCUIApplication) {
        if dismissMorphCard(in: app) {
            Thread.sleep(forTimeInterval: 0.6)
            return
        }
        let region = app.otherElements["PopoverDismissRegion"]
        if region.waitForExistence(timeout: 2) {
            region.tap()
        }
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// Morph cards have no popover dismiss region. A tap in the sidebar, on the
    /// opposite side from the card, collapses them.
    private func dismissMorphCard(in app: XCUIApplication) -> Bool {
        let top = app.descendants(matching: .any)["sync.panel"].exists
            || app.buttons["sessions.newWorkspace"].exists
            || app.staticTexts["refresh.unreachable"].exists
        let bottom = app.descendants(matching: .any)["connection.panel"].exists
            || app.descendants(matching: .any)["balance.panel"].exists
            || app.buttons["sidebar.settings.menu"].exists
        guard top || bottom else { return false }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: top ? 0.78 : 0.16)).tap()
        return true
    }

    /// Every small window, out of the control that opens it, and the turn index.
    func testWindowsTour() {
        // The sidebar's windows.
        var app = launch(session: nil, language: "en", pending: true)
        _ = app.buttons["sessions.new"].waitForExistence(timeout: 20)
        settled(app.buttons["sessions.hosts"])
        app.buttons["sessions.hosts"].tap()
        shoot("w01-computers")
        dismissWindow(app)
        app.buttons["sidebar.connection"].tap()
        shoot("w02-connection", settle: 5)
        dismissWindow(app)
        app.buttons["sessions.new"].tap()
        shoot("w03-new-session")
        dismissWindow(app)
        app.buttons["sessions.refresh"].tap()
        shoot("w04-refresh", settle: 2)
        dismissWindow(app)
        app.buttons["sidebar.settings"].tap()
        if app.buttons["sidebar.settings.open"].waitForExistence(timeout: 2) {
            app.buttons["sidebar.settings.open"].tap()
        }
        shoot("w05-settings")
        dismissWindow(app)
        app.terminate()

        // The conversation, its windows, and the turn index.
        app = launch(session: "first", language: "en", pending: false)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 2)
        app.buttons["composer.model"].tap()
        shoot("w06-model")
        dismissWindow(app)
        app.buttons["composer.context"].tap()
        shoot("w07-context")
        dismissWindow(app)
        app.buttons["composer.commands"].tap()
        shoot("w08-commands")
        dismissWindow(app)
        app.buttons["composer.permissions"].tap()
        if app.buttons["permission.row.danger-full-access"].waitForExistence(timeout: 5) {
            app.buttons["permission.row.danger-full-access"].tap()
        }
        shoot("w09-permissions")
        dismissWindow(app)

        // The index, by a drag to the left across the conversation.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.45))
        let finish = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.47))
        start.press(forDuration: 0.05, thenDragTo: finish)
        shoot("w10-turn-index")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'turnIndex.entry.'"))
        if rows.count > 0 {
            rows.element(boundBy: 0).tap()
            shoot("w11-jumped", settle: 1.0)
        }
        // And by the title.
        app.buttons["session.turnIndex"].tap()
        shoot("w12-turn-index-title")
        app.terminate()
    }


    /// The iPad: the index as a column, and as the rail when it is put away.
    func testPadTour() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("an iPad tour") }
        let app = launch(session: "first", language: "en", pending: false, paid: true)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        shoot("p01-rail", settle: 2)
        app.buttons["shell.turnIndexToggle"].tap()
        shoot("p02-index-column", settle: 1.5)
        app.buttons["sidebar.connection"].tap()
        shoot("p03-connection", settle: 5)
        app.terminate()
    }

    // MARK: - README Apple Design Showcase

    private static let showcasePairing =
        "mizar://pair?h=127.0.0.1%3A\(mockPort)&c=MOCK-CODE&n=MacBook%20Pro&v=1"

    private var shotSuffix: String {
        ProcessInfo.processInfo.environment["MIZAR_SHOT_SUFFIX"] ?? ""
    }

    private func resetShowcase(pending: Bool) {
        let query = "showcase=1&balance=ready&postChange=1&pending=\(pending ? 1 : 0)"
        let url = URL(string: "http://127.0.0.1:\(Self.mockPort)/reset?\(query)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let done = expectation(description: "reset-showcase")
        URLSession.shared.dataTask(with: request) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 6)
    }

    private func launchShowcase(
        session: String?,
        pending: Bool,
        freshAccount: Bool = false,
    ) -> XCUIApplication {
        resetShowcase(pending: pending)
        let app = XCUIApplication()
        var arguments = [
            "-mizarPairURI", Self.showcasePairing,
            "-mizarFreshStart",
            "-mizarSkipPermissionPrompts",
            "-mizarSkipLoginGate",
            "-mizarSkipOnboarding",
            "-mizarSkipSplash",
            "-mizarSkipNaming",
            "-mizarDirectConnection",
            "-mizarLocalNetworkRoute",
            "-mizarLocalNetwork",
            "-mizarMockPaid",
            "-mizarCreditsFixture",
            "-mizar.interfaceTour.completed", "YES",
            "-mizarAccountURL", "http://127.0.0.1:\(Self.mockPort)",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
        ]
        if freshAccount {
            arguments.append("-mizarAccountFreshStart")
        }
        if let session {
            arguments += ["-mizarSelectSession", session]
        }
        app.launchArguments = arguments
        app.launch()
        let tourSkip = app.buttons["interfaceTour.skip"]
        if tourSkip.waitForExistence(timeout: 2), tourSkip.isHittable {
            tourSkip.tap()
            Thread.sleep(forTimeInterval: 0.4)
        }
        let skip = app.buttons["rename.skip"]
        if skip.waitForExistence(timeout: 2) {
            settled(skip)
            skip.tap()
        }
        return app
    }

    /// Sign in with the mock host's built-in fixture account if not already signed in,
    /// then return to the Settings directory root.
    private func ensureShowcaseSignedIn(in app: XCUIApplication) {
        let accountRow = app.descendants(matching: .any)["settings.account"].firstMatch
        guard accountRow.waitForExistence(timeout: 8) else { return }
        let name = app.descendants(matching: .any)["settings.account.name"].firstMatch
        if name.exists && name.label == "shirazu" {
            return
        }
        settled(accountRow)
        accountRow.tap()
        let identifier = app.textFields["account.identifier"]
        if identifier.waitForExistence(timeout: 6) {
            settled(identifier)
            identifier.tap()
            identifier.typeText("shirazu")
            let password = app.secureTextFields["account.password"]
            if settled(password) {
                password.tap()
                password.typeText("mizar-test-password")
            }
            let submit = app.buttons["account.submit"]
            if settled(submit) {
                submit.tap()
            }
            _ = app.descendants(matching: .any)["account.username"].firstMatch
                .waitForExistence(timeout: 10)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.waitForExistence(timeout: 4), back.isHittable {
            back.tap()
            _ = app.buttons["settings.done"].waitForExistence(timeout: 6)
        }
    }

    private func openShowcaseSettings(in app: XCUIApplication) {
        let tourSkip = app.buttons["interfaceTour.skip"]
        if tourSkip.waitForExistence(timeout: 1.5), tourSkip.isHittable {
            tourSkip.tap()
            Thread.sleep(forTimeInterval: 0.4)
        }
        if app.buttons["shell.sidebarToggle"].waitForExistence(timeout: 6),
           app.buttons["shell.sidebarToggle"].isHittable {
            app.buttons["shell.sidebarToggle"].tap()
            Thread.sleep(forTimeInterval: 0.8)
            if tourSkip.waitForExistence(timeout: 1.5), tourSkip.isHittable {
                tourSkip.tap()
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
        for _ in 0..<3 {
            let gear = app.buttons["sidebar.settings"]
            if settled(gear) { gear.tap() }
            let openItem = app.buttons["sidebar.settings.open"]
            if openItem.waitForExistence(timeout: 2.5), openItem.isHittable {
                openItem.tap()
            }
            if app.buttons["settings.done"].waitForExistence(timeout: 4) { break }
        }
    }

    /// Captures the full Apple Design README showcase on iPhone.
    ///
    /// Invoke once in Light mode and once in Dark mode (with `xcrun simctl ui ... appearance`
    /// and `TEST_RUNNER_MIZAR_SHOT_SUFFIX=-light` / `-dark`).
    func testReadmeShowcasePhone() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("an iPhone tour") }

        // 1. Launch on Home, open Settings, sign in cleanly, capture Settings + Appearance + Home.
        var app = launchShowcase(session: nil, pending: false, freshAccount: true)
        _ = app.descendants(matching: .any)["home.heatmap"].firstMatch.waitForExistence(timeout: 20)
        openShowcaseSettings(in: app)
        ensureShowcaseSignedIn(in: app)
        shoot("settings\(shotSuffix)", settle: 1.2)

        let appearance = app.buttons["settings.topic.appearance"]
        if settled(appearance) {
            appearance.tap()
            _ = app.descendants(matching: .any)["settings.page.appearance"].firstMatch
                .waitForExistence(timeout: 8)
            shoot("appearance\(shotSuffix)", settle: 1.6)
        }

        let done = app.buttons["settings.done"]
        if settled(done) { done.tap() }
        // Close sidebar if it stayed open behind settings.
        let dismiss = app.buttons["shell.dismissSidebar"]
        if dismiss.waitForExistence(timeout: 2), dismiss.isHittable {
            dismiss.tap()
        }
        _ = app.descendants(matching: .any)["home.heatmap"].firstMatch.waitForExistence(timeout: 10)
        shoot("home\(shotSuffix)", settle: 2.0)

        // 2. Main rich conversation + Liquid Glass sidebar + delivered file preview + composer morph.
        app.terminate()
        app = launchShowcase(session: "session-mock-0001", pending: false)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        let deliverable = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH '.deliverable.0'"),
        ).firstMatch
        _ = deliverable.waitForExistence(timeout: 12)
        shoot("conversation\(shotSuffix)", settle: 2.2)

        // Sidebar with tucked conversation card on the right.
        if settled(app.buttons["shell.sidebarToggle"]) {
            app.buttons["shell.sidebarToggle"].tap()
            Thread.sleep(forTimeInterval: 0.9)
            shoot("sidebar\(shotSuffix)", settle: 1.0)
            if settled(app.buttons["shell.dismissSidebar"]) {
                app.buttons["shell.dismissSidebar"].tap()
                Thread.sleep(forTimeInterval: 0.7)
            }
        }

        // Delivered Markdown file preview sheet.
        if settled(deliverable) {
            deliverable.tap()
            _ = app.descendants(matching: .any)["preview.markdown"].firstMatch
                .waitForExistence(timeout: 10)
            shoot("preview\(shotSuffix)", settle: 1.5)
            if settled(app.buttons["preview.close"]) {
                app.buttons["preview.close"].tap()
                Thread.sleep(forTimeInterval: 0.7)
            }
        }

        // Active composer floating rail + in-place Liquid Glass Model/Effort morph card.
        let field = app.textViews["composer.field"]
        if settled(field) {
            field.tap()
            Thread.sleep(forTimeInterval: 1.0)
            let modelChip = app.buttons["composer.model"]
            if settled(modelChip) {
                modelChip.tap()
                shoot("composer-morph\(shotSuffix)", settle: 1.2)
            }
        }

        // 3. Docked interactive approval above the Liquid Glass composer.
        app.terminate()
        app = launchShowcase(session: "session-mock-0001", pending: true)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        shoot("approval\(shotSuffix)", settle: 2.5)
        app.terminate()
    }

    /// Captures the landscape multi-pane Apple Design README showcase on iPad.
    func testReadmeShowcasePad() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("an iPad tour") }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 0.5)

        var app = launchShowcase(session: "session-mock-0001", pending: false)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        // Ensure signed in so avatar + balance + workspaces look complete.
        let gear = app.buttons["sidebar.settings"]
        if settled(gear) {
            gear.tap()
            let openItem = app.buttons["sidebar.settings.open"]
            if openItem.waitForExistence(timeout: 2.5), openItem.isHittable {
                openItem.tap()
            }
            if app.buttons["settings.done"].waitForExistence(timeout: 6) {
                ensureShowcaseSignedIn(in: app)
                app.buttons["settings.done"].tap()
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
        // Relaunch cleanly into the session so sidebar + conversation + turn index settle cleanly.
        app.terminate()
        app = launchShowcase(session: "session-mock-0001", pending: false)
        _ = app.textViews["composer.field"].waitForExistence(timeout: 20)
        let toggle = app.buttons["shell.turnIndexToggle"]
        if settled(toggle) {
            toggle.tap()
        }
        shoot("ipad\(shotSuffix)", settle: 2.2)
        app.terminate()
    }

}
