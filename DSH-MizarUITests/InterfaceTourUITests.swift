//
//  InterfaceTourUITests.swift
//  DSH-MizarUITests
//
//  Focused regression cover for the two-segment interface tour. The mock host
//  provides the ordinary eligible shell and one existing session; every launch
//  remains on the replay/mock path.
//

import XCTest

final class InterfaceTourUITests: AppFlowTestBase {
    override class var mockPort: Int { MockPorts.port(for: String(describing: self)) }

    private static let testArgument = "-mizarTestInterfaceTour"
    private static let resetArgument = "-mizarResetInterfaceTour"
    /// The stable accessibility values are ``InterfaceTourCoordinator.Step``'s
    /// raw values. The fixture always has computer and new-controls steps; agent
    /// is conditional, so the assertions accept the complete possible set.
    private static let navigationSteps: Set<String> = [
        "navigation", "computer", "agent", "newControls", "settings",
    ]
    private static let conversationSteps: Set<String> = [
        "turns", "model", "prompt", "enhance", "commands",
    ]

    private enum StepTransition {
        case moved(String)
        case waiting
        case unavailable
    }

    /// The card carries its stable current step as its accessibility value.
    private func card(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["interfaceTour.card"]
    }

    private func step(in app: XCUIApplication) -> String? {
        let tourCard = card(in: app)
        guard tourCard.exists,
              tourCard.isHittable,
              let value = tourCard.value as? String,
              !value.isEmpty
        else { return nil }
        return value
    }

    private func waitForStep(
        matching allowed: Set<String>,
        in app: XCUIApplication,
        timeout: TimeInterval = AppFlowTestBase.patience,
    ) -> String? {
        let tourCard = card(in: app)
        guard tourCard.waitForExistence(timeout: timeout) else { return nil }
        let landed = XCTNSPredicateExpectation(
            predicate: NSPredicate { object, _ in
                guard let element = object as? XCUIElement,
                      let value = element.value as? String
                else { return false }
                return element.exists && element.isHittable && allowed.contains(value)
            },
            object: tourCard,
        )
        guard XCTWaiter().wait(for: [landed], timeout: timeout) == .completed else { return nil }
        return step(in: app)
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForTourToClear(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false OR hittable == false"),
            object: card(in: app),
        )
        return XCTWaiter().wait(for: [cleared], timeout: timeout) == .completed
    }

    /// A highlighted sidebar can be visually open while its unhighlighted
    /// controls remain blocked from hit testing by the tour.
    private func openSidebarDuringTour(_ app: XCUIApplication) {
        let dismiss = app.buttons["shell.dismissSidebar"]
        if dismiss.waitForExistence(timeout: 2),
           dismiss.isHittable,
           dismiss.label == "Close sidebar" {
            return
        }

        let toggle = app.buttons["shell.sidebarToggle"]
        guard toggle.waitForExistence(timeout: 3) else {
            XCTFail("the tour exposed neither its open-sidebar dismiss marker nor the main toggle")
            return
        }
        let toggleLabel = toggle.exists ? toggle.label : "<replaced>"
        if toggle.exists, toggleLabel != "Hide sidebar", toggle.isHittable {
            toggle.tap()
        }
        if dismiss.waitForExistence(timeout: 5),
           dismiss.isHittable,
           dismiss.label == "Close sidebar" {
            return
        }

        // Opening the real control can advance the first navigation step. The
        // upgrade regression covers that transition; accept it here as the
        // second proof that the sidebar request took effect.
        let advanced = waitForStep(
            matching: Self.navigationSteps.subtracting(["navigation"]),
            in: app,
            timeout: 5,
        )
        guard advanced != nil else {
            XCTFail("the tour's sidebar did not open (toggle label \(toggleLabel))")
            return
        }
    }

    /// Wait for the sidebar footer to stop moving before aiming at the gear.
    private func settledSidebarSettings(in app: XCUIApplication) -> CGRect? {
        let marker = app.buttons["sessions.new"]
        if !(marker.exists && marker.isHittable) {
            let dismiss = app.buttons["shell.dismissSidebar"]
            if !(dismiss.exists && dismiss.isHittable && dismiss.label == "Close sidebar") {
                let toggle = app.buttons["shell.sidebarToggle"]
                if toggle.waitForExistence(timeout: Self.patience), toggle.isHittable {
                    toggle.tap()
                }
            }
        }

        let gear = app.buttons["sidebar.settings"]
        let deadline = Date().addingTimeInterval(Self.patience)
        var previous = CGRect.null
        var stableSamples = 0
        while Date() < deadline {
            if gear.exists, gear.isHittable {
                let current = gear.frame
                if !current.isEmpty, current == previous {
                    stableSamples += 1
                    if stableSamples >= 2 { return current }
                } else {
                    previous = current
                    stableSamples = 0
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return nil
    }

    /// Open Settings after the post-skip relaunch without using the shared
    /// helper's first-frame tap. A moving footer can land on Balance instead.
    private func openSettingsAfterSkip(_ app: XCUIApplication) {
        for _ in 0..<3 {
            guard settledSidebarSettings(in: app) != nil else {
                XCTFail("the sidebar footer did not settle on the Settings control")
                return
            }
            app.buttons["sidebar.settings"].coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5),
            ).tap()
            if app.buttons["sidebar.settings.open"].waitForExistence(timeout: 2) {
                app.buttons["sidebar.settings.open"].tap()
            }
            if app.buttons["settings.done"].waitForExistence(timeout: 4) { return }

            let balancePanel = app.descendants(matching: .any)["balance.panel"]
            if balancePanel.exists {
                attachScreenshot(of: app, named: "interface-tour-settings-balance-misfire")
                let workspaces = app.staticTexts["Workspaces"]
                if workspaces.exists, workspaces.isHittable {
                    workspaces.tap()
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.16)).tap()
                }
                let closed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"),
                    object: balancePanel,
                )
                if XCTWaiter().wait(for: [closed], timeout: 5) != .completed {
                    XCTFail("the accidental Balance panel did not close")
                    return
                }
            }
        }
        attachScreenshot(of: app, named: "interface-tour-settings-open-failure")
        XCTFail("Settings did not open after the post-skip sidebar settled")
    }

    /// Continue from the state actually on screen. The approved last-left
    /// transition can dismiss the card while it waits for a session, so
    /// disappearance is a valid outcome rather than a missing step.
    private func tapNext(in app: XCUIApplication, from current: String) -> StepTransition {
        let next = app.buttons["interfaceTour.next"]
        guard next.waitForExistence(timeout: Self.patience) else { return .unavailable }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
            object: next,
        )
        guard XCTWaiter().wait(for: [ready], timeout: 5) == .completed else { return .unavailable }
        let tourCard = card(in: app)
        next.tap()
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { object, _ in
                guard let element = object as? XCUIElement else { return false }
                if !element.exists { return true }
                return (element.value as? String) != current
            },
            object: tourCard,
        )
        guard XCTWaiter().wait(for: [settled], timeout: Self.patience) == .completed else {
            return tourCard.exists ? .unavailable : .waiting
        }
        guard let nextStep = step(in: app) else { return .waiting }
        return .moved(nextStep)
    }

    private func tourArguments(
        session: String? = nil,
        freshStart: Bool,
        resetInterfaceTour: Bool,
    ) -> [String] {
        var arguments = Self.arguments(
            pairing: true,
            session: session,
            language: "en",
            freshStart: freshStart,
            skipOnboarding: true,
        )
        if resetInterfaceTour { arguments.append(Self.resetArgument) }
        arguments.append(Self.testArgument)
        return arguments
    }

    private func launchTour(freshStart: Bool = true, resetInterfaceTour: Bool = true) -> XCUIApplication {
        var extraArguments: [String] = []
        if resetInterfaceTour { extraArguments.append(Self.resetArgument) }
        extraArguments.append(Self.testArgument)
        return launch(
            session: nil,
            pending: false,
            running: false,
            freshStart: freshStart,
            extraArguments: extraArguments,
        )
    }

    private func relaunch(_ app: XCUIApplication, session: String? = nil) {
        app.terminate()
        app.launchArguments = tourArguments(
            session: session,
            freshStart: false,
            resetInterfaceTour: false,
        )
        app.launch()
        dismissSystemAlertIfPresent(app)
    }

    /// Advance until the final navigation step really hands off to the
    /// conversation chapter. A drawer transition can make the card disappear
    /// for a frame, so an unavailable Next button is retried until the card
    /// either settles or stays hidden from the real handoff.
    private func completeNavigationChapter(
        in app: XCUIApplication,
        startingAt initial: String,
    ) -> String? {
        var current = initial
        var sawSettings = current == "settings"

        for _ in 0..<12 {
            if current == "settings" { sawSettings = true }
            switch tapNext(in: app, from: current) {
            case .moved(let moved):
                guard Self.navigationSteps.contains(moved) else {
                    XCTFail("the conversation chapter started before the left chapter completed at \(moved)")
                    return nil
                }
                current = moved
            case .waiting:
                guard sawSettings, current == "settings" else {
                    XCTFail("the card dismissed before the settings navigation step completed")
                    return nil
                }
                return current
            case .unavailable:
                // A drawer settle or card re-layout may hide the card briefly.
                // Wait for a real step to reappear; if it stays hidden after
                // settings, that is the expected conversation handoff.
                if let settled = waitForStep(matching: Self.navigationSteps, in: app, timeout: 5) {
                    current = settled
                } else if sawSettings, current == "settings" {
                    return current
                } else {
                    XCTFail("the navigation chapter disappeared before reaching settings")
                    return nil
                }
            }
        }

        XCTFail("the navigation chapter did not complete from \(initial)")
        return nil
    }

    /// A regular install remains quiet. Completing the upgrade launch then
    /// starts the automatic tour, leaves its shelf control live, and advances
    /// through each left-segment step without leaving the mock shell.
    func testUpgradeStartsTourAndAdvancesThroughLeftPhase() throws {
        let regular = launch(
            pending: false,
            running: false,
            freshStart: true,
            extraArguments: [Self.resetArgument],
        )
        expect(regular.buttons["shell.sidebarToggle"], "the regular launch never reached an eligible shell")
        attachScreenshot(of: regular, named: "interface-tour-suppressed-launch-start")
        XCTAssertTrue(
            waitForTourToClear(in: regular, timeout: 3),
            "a regular UI-test launch left an actionable interface-tour overlay",
        )
        XCTAssertTrue(
            regular.buttons["shell.sidebarToggle"].isHittable,
            "the suppressed launch did not leave the ordinary shell interactive",
        )
        regular.terminate()

        let app = XCUIApplication()
        app.launchArguments = tourArguments(
            freshStart: false,
            resetInterfaceTour: false,
        )
        app.launch()
        dismissSystemAlertIfPresent(app)

        let first = try XCTUnwrap(
            waitForStep(matching: Self.navigationSteps, in: app),
            "the upgraded eligible shell did not start the navigation tour chapter",
        )
        attachScreenshot(of: app, named: "interface-tour-left-initial")
        expect(app.descendants(matching: .any)["interfaceTour.title"], "the tour card has no stable title")

        let sidebarControl = app.buttons["shell.sidebarToggle"]
        XCTAssertFalse(
            app.buttons["sessions.new"].isHittable,
            "the pre-tour shell already had its sidebar open",
        )
        let controlReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"),
            object: sidebarControl,
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [controlReady], timeout: 5),
            .completed,
            "the spotlighted sidebar control is covered",
        )
        sidebarControl.tap()
        XCTAssertTrue(
            sidebar(app.buttons["sessions.new"], isOut: true),
            "the original sidebar control did not open the real sidebar through the tour",
        )

        // The real control may itself advance the approved flow. Continue from
        // whatever is on screen now, and use the card's Next control instead of
        // tapping through a newly spotlighted target that the card may cover.
        var visited = [first]
        var current = first
        if let afterControl = step(in: app) {
            XCTAssertTrue(
                Self.navigationSteps.contains(afterControl),
                "the sidebar control moved outside the navigation chapter: \(afterControl)",
            )
            current = afterControl
            if afterControl != first { visited.append(afterControl) }
        }
        advanceLeft: for _ in 0..<8 {
            switch tapNext(in: app, from: current) {
            case .moved(let moved):
                XCTAssertTrue(
                    Self.navigationSteps.contains(moved),
                    "the session-less fixture left the navigation chapter at \(moved)",
                )
                current = moved
                visited.append(moved)
            case .waiting:
                XCTAssertFalse(card(in: app).exists, "the tour stopped advancing but left the card visible")
                break advanceLeft
            case .unavailable:
                break advanceLeft
            }
        }

        XCTAssertGreaterThanOrEqual(
            Set(visited).count,
            2,
            "the left segment never advanced from its first stable step: \(visited)",
        )
        if card(in: app).exists {
            XCTAssertEqual(step(in: app), current, "the visible tour step drifted without a user action")
        }
    }

    /// A process restart without a fresh reset resumes the exact step that was
    /// left on screen.
    func testRelaunchRestoresTheSameUnfinishedStep() throws {
        let app = launchTour()
        let first = try XCTUnwrap(
            waitForStep(matching: Self.navigationSteps, in: app),
            "the fresh eligible shell did not start the navigation tour chapter",
        )
        XCTAssertEqual(first, "navigation", "the fresh tour did not start at navigation")

        // XCTest reports this button as not hittable on the relaunch path even
        // though its enabled center reliably performs navigation -> computer.
        let next = app.buttons["interfaceTour.next"]
        guard next.waitForExistence(timeout: Self.patience) else {
            XCTFail("the navigation step has no Next control")
            return
        }
        let tourCard = card(in: app)
        let screenFrame = app.frame
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { object, _ in
                guard let button = object as? XCUIElement,
                      button.exists,
                      tourCard.exists,
                      button.isEnabled
                else { return false }
                let buttonFrame = button.frame
                let cardFrame = tourCard.frame
                return !buttonFrame.isEmpty
                    && screenFrame.contains(buttonFrame)
                    && cardFrame.contains(buttonFrame)
            },
            object: next,
        )
        guard XCTWaiter().wait(for: [ready], timeout: Self.patience) == .completed else {
            XCTFail("Next was not enabled with a non-empty frame inside the card and screen")
            return
        }
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let second = try XCTUnwrap(
            waitForStep(matching: ["computer"], in: app),
            "Next did not move the unfinished tour to computer",
        )

        relaunch(app)

        let restored = try XCTUnwrap(
            waitForStep(matching: [second], in: app, timeout: 12),
            "the unfinished tour did not return after relaunch",
        )
        XCTAssertEqual(restored, second, "relaunch resumed a different interface-tour step")
    }

    /// Skip ends the upgrade pass for this installation, then the About shelf's
    /// explicit replay row starts it again on the same data.
    func testSkipPersistsAndAboutReplayRestartsTheTour() throws {
        let app = launchTour()
        _ = try XCTUnwrap(
            waitForStep(matching: Self.navigationSteps, in: app),
            "the fresh eligible shell did not start the navigation tour chapter",
        )

        let skip = app.buttons["interfaceTour.skip"]
        expect(skip, "the tour has no skip control")
        attachScreenshot(of: app, named: "interface-tour-skip-before-tap")
        skip.tap()
        let skipped = waitForTourToClear(in: app, timeout: 8)
        attachScreenshot(
            of: app,
            named: skipped ? "interface-tour-skip-after-tap" : "interface-tour-skip-failure",
        )
        XCTAssertTrue(skipped, "Skip left an actionable interface-tour overlay")
        XCTAssertTrue(
            app.buttons["shell.sidebarToggle"].isHittable,
            "Skip did not return the shell to an interactive state",
        )

        relaunch(app)
        XCTAssertTrue(
            app.buttons["shell.sidebarToggle"].waitForExistence(timeout: Self.patience),
            "the skipped installation did not return to the shell",
        )
        XCTAssertTrue(
            waitForTourToClear(in: app, timeout: 3),
            "the skipped automatic tour returned as an actionable overlay after relaunch",
        )
        XCTAssertTrue(
            app.buttons["shell.sidebarToggle"].isHittable,
            "the skipped installation did not leave the shell interactive after relaunch",
        )

        openSettingsAfterSkip(app)
        openSettingsTopic("about", in: app)
        let replay = app.descendants(matching: .any)["settings.about.interfaceTour"].firstMatch
        XCTAssertTrue(revealInSettings(replay, in: app), "About & More has no interface-tour replay row")
        replay.tap()

        XCTAssertNotNil(
            waitForStep(matching: Self.navigationSteps, in: app),
            "the manual About replay did not start the interface tour",
        )
    }

    /// The right segment does not start until a session exists. Choosing the
    /// mock's existing session exposes the right-side step and the real turn
    /// index beneath it.
    func testRightPhaseWaitsForAndEntersFromAnExistingSession() throws {
        let app = launchTour()
        var current = try XCTUnwrap(
            waitForStep(matching: Self.navigationSteps, in: app),
            "the fresh eligible shell did not start the navigation tour chapter",
        )
        attachScreenshot(of: app, named: "interface-tour-right-stage-start")

        openSidebarDuringTour(app)
        if let afterDrawer = step(in: app) {
            XCTAssertTrue(
                Self.navigationSteps.contains(afterDrawer),
                "opening the sidebar left the navigation chapter at \(afterDrawer)",
            )
            current = afterDrawer
        }
        guard let finalNavigationStep = completeNavigationChapter(in: app, startingAt: current) else {
            return
        }
        XCTAssertEqual(finalNavigationStep, "settings", "the left chapter skipped its final settings step")
        XCTAssertFalse(
            card(in: app).exists,
            "the left chapter completed without entering its waiting state",
        )

        openSidebar(app)
        let workspace = app.buttons["workspace./Users/you/projects/demo"]
        let session = app.buttons["session.live.session-mock-0001"]
        XCTAssertTrue(expand(workspace, revealing: session), "the mock's eligible existing session is missing")
        session.tap()

        _ = try XCTUnwrap(
            waitForStep(matching: Self.conversationSteps, in: app),
            "opening an eligible existing session did not enter the conversation tour chapter",
        )

        attachScreenshot(of: app, named: "interface-tour-right-initial")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.58))
        let finish = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.58))
        start.press(forDuration: 0.05, thenDragTo: finish)
        let firstTurn = app.buttons["turnIndex.entry.1"]
        XCTAssertTrue(
            firstTurn.waitForExistence(timeout: Self.patience),
            "a right-to-left conversation drag did not open the real turn index during the tour",
        )
        attachScreenshot(of: app, named: "interface-tour-right-index-open")
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
            object: app.buttons["interfaceTour.next"],
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [ready], timeout: Self.patience),
            .completed,
            "the opened turn index left the interface-tour Next control disabled",
        )
    }
}
