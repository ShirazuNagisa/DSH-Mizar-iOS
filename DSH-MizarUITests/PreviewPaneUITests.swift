//
//  PreviewPaneUITests.swift
//  DSH-MizarUITests
//
//  A delivered file, from the card under the answer to the preview sheet.
//
//  The sheet replaced the drawer's third page, so what these tests assert
//  changed with it — and one of them is new in kind:
//
//    - **A tap gets there, and nothing else does.** Opening the drawer on the
//      session-info page and looking at it must not produce a preview; only a tap
//      on a file may. That is the property the old page could not have, because
//      it was mounted all the time.
//    - **The file is really read.** The text in the sheet is the fixture's own
//      document, which the app could only have got from `file.stat` and
//      `file.read` against the mock host.
//    - **A second look reads again only if it must.** One `file.stat` per open,
//      no second `file.read`: the copy on disk is used when the host agrees it
//      is current.
//

import XCTest

final class PreviewPaneUITests: XCTestCase {
    /// This class's mock-host primary port; the table is `MockPorts`.
    private static let mockPort = MockPorts.port(for: "PreviewPaneUITests")
    /// The mock host this suite drives.
    private static let mockPairingURI =
        "mizar://pair?h=127.0.0.1%3A\(mockPort)&c=MOCK-CODE&n=Mock%20Mac&v=1"
    private static let mockBaseURL = "http://127.0.0.1:\(mockPort)"
    /// How long to wait for the host (or a screen) to answer.
    private static let patience: TimeInterval = 20
    /// A naming prompt appears only on the first pairing.
    private static let namingPatience: TimeInterval = 3
    /// The sentence the fixture document carries.
    private static let documentMarker = "This file was read from the computer."

    override func setUp() {
        continueAfterFailure = false
        Self.setMockDeliverables(false)
        Self.resetMockHost()
    }

    override func tearDown() {
        // The card is a row under every answer, so a suite that left it on would
        // move every later suite's screen down by one row.
        Self.setMockDeliverables(false)
    }

    // MARK: - The sheet

    /// Tap the card the model delivered, and read the file it names.
    func testTappingADeliveredFileOpensItsPreview() {
        Self.setMockDeliverables(true)
        let app = launch()
        openSessionIfNeeded(app)

        let card = app.buttons["turn.1.deliverable.0"]
        XCTAssertTrue(
            card.waitForExistence(timeout: Self.patience),
            "the delivered file has no card under the answer",
        )
        XCTAssertTrue(
            card.label.contains("delivered.md"),
            "the card does not name the file: \(card.label)",
        )
        card.tap()

        // The header names the file, and the body is the document's own text.
        let title = app.staticTexts["preview.title"]
        XCTAssertTrue(
            title.waitForExistence(timeout: Self.patience),
            "the preview sheet never appeared. \(app.debugDescription)",
        )
        XCTAssertTrue(
            title.label.contains("delivered.md"),
            "the sheet's title is not the file's name: \(title.label)",
        )
        let close = app.buttons["preview.close"]
        XCTAssertTrue(close.exists, "the sheet has no close button")
        XCTAssertTrue(app.buttons["preview.share"].exists, "the sheet has no share button")
        XCTAssertTrue(
            body(in: app).waitForExistence(timeout: Self.patience),
            "the sheet never showed the file's contents",
        )
        shoot("14-preview-sheet")
    }

    /// A delivered source file opens as text, with every line read.
    func testATappedSourceFileIsDrawnAsText() {
        Self.setMockDeliverables(true, file: "code")
        let app = launch()
        openSessionIfNeeded(app)

        let card = app.buttons["turn.1.deliverable.0"]
        XCTAssertTrue(card.waitForExistence(timeout: Self.patience), "the source file has no card under the answer")
        XCTAssertTrue(
            card.label.contains("demo.swift"),
            "the card does not name the source file: \(card.label)",
        )
        card.tap()

        let code = app.textViews["preview.code"]
        XCTAssertTrue(
            code.waitForExistence(timeout: Self.patience),
            "the source preview never appeared. \(app.debugDescription)",
        )
        XCTAssertTrue(
            (code.value as? String)?.contains("MIZAR_SOURCE_MARKER") == true,
            "the source preview does not hold the file's text: \(String(describing: code.value))",
        )
        XCTAssertTrue(app.buttons["preview.code.menu"].waitForExistence(timeout: Self.patience), "the code options menu never appeared")
        XCTAssertFalse(app.buttons["preview.close"].exists, "source preview should show only the code options menu on the trailing side")
    }

    /// A delivered PNG opens in the image viewer.
    func testATappedImageIsDrawn() {
        Self.setMockDeliverables(true, file: "image")
        let app = launch()
        openSessionIfNeeded(app)

        let card = app.buttons["turn.1.deliverable.0"]
        XCTAssertTrue(card.waitForExistence(timeout: Self.patience), "the image has no card under the answer")
        XCTAssertTrue(
            card.label.contains("chart.png"),
            "the card does not name the image: \(card.label)",
        )
        card.tap()

        let image = app.descendants(matching: .any)["preview.image"]
        XCTAssertTrue(
            image.waitForExistence(timeout: Self.patience),
            "the image preview never appeared. \(app.debugDescription)",
        )
    }

    /// A second look at the same file does not read the bytes again.
    ///
    /// The evidence is the mock's own method counter: one `file.stat` per open
    /// (the cache is only trusted when the host agrees it is current) and no
    /// second `file.read`, because the bytes are already on the phone. The close
    /// in between is the sheet's own button, which is the path an operator takes.
    func testASecondLookDoesNotReadTheFileAgain() {
        Self.setMockDeliverables(true)
        let app = launch()
        openSessionIfNeeded(app)

        let card = app.buttons["turn.1.deliverable.0"]
        XCTAssertTrue(card.waitForExistence(timeout: Self.patience), "no delivered file card")
        card.tap()
        XCTAssertTrue(body(in: app).waitForExistence(timeout: Self.patience), "the first open did not read the file")
        let readsAfterFirst = Self.methodCount("file.read")
        let statsAfterFirst = Self.methodCount("file.stat")
        XCTAssertGreaterThan(readsAfterFirst, 0, "the first open never asked the computer for the file")

        let close = app.buttons["preview.close"]
        XCTAssertTrue(close.waitForExistence(timeout: Self.patience), "the sheet has no close button")
        close.tap()
        // The sheet is gone, and the conversation is where it was.
        XCTAssertTrue(
            waitForDisappearance(of: app.buttons["preview.close"]),
            "the sheet did not close",
        )
        XCTAssertTrue(card.waitForExistence(timeout: Self.patience), "the card went away with the sheet")
        card.tap()
        XCTAssertTrue(body(in: app).waitForExistence(timeout: Self.patience), "the second open showed nothing")

        XCTAssertEqual(
            Self.methodCount("file.read"),
            readsAfterFirst,
            "the second look read the file again instead of using the cache",
        )
        // And it did ask whether the copy is still current, exactly once.
        XCTAssertEqual(
            Self.methodCount("file.stat"),
            statsAfterFirst + 1,
            "the second look did not re-validate the file with one stat",
        )
    }

    /// Only a tap opens the sheet: looking at the drawer's session-info page
    /// does not.
    func testNoSheetOpensWithoutATap() {
        let app = launch(openSessionInfo: true)

        // The third page is the conversation's information now.
        let info = app.descendants(matching: .any)["sessionInfo.page"]
        XCTAssertTrue(
            info.waitForExistence(timeout: Self.patience),
            "the drawer did not open on the session-info page. \(app.debugDescription)",
        )
        XCTAssertFalse(
            app.buttons["preview.close"].exists,
            "a preview opened without a file being tapped",
        )
        XCTAssertFalse(app.staticTexts["preview.title"].exists, "a preview sheet was presented unasked")
    }

    // MARK: - Evidence

    /// Write a picture of the screen, when the run was given a folder.
    ///
    /// The same contract as `ScreenshotTour`: `TEST_RUNNER_MIZAR_SHOTS` on the
    /// xcodebuild side arrives here as `MIZAR_SHOTS`, and a run without it takes
    /// no pictures (a normal regression run should not write into /tmp).
    private func shoot(_ name: String) {
        guard let path = ProcessInfo.processInfo.environment["MIZAR_SHOTS"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    // MARK: - Plumbing

    /// The document's text, as one element.
    private func body(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", Self.documentMarker),
        ).firstMatch
    }

    /// Wait for an element to leave the screen.
    private func waitForDisappearance(of element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element,
        )
        return XCTWaiter().wait(for: [gone], timeout: Self.patience) == .completed
    }

    /// - Parameter openSessionInfo: whether to launch with the right drawer
    ///   already on the session-info page.
    /// - Returns: the running application.
    private func launch(openSessionInfo: Bool = false) -> XCUIApplication {
        var arguments: [String] = [
            "-mizarPairURI", Self.mockPairingURI,
            "-mizarFreshStart",
            "-mizarSkipPermissionPrompts", "-mizarSkipLoginGate", "-mizarSkipOnboarding", "-mizarCreditsFixture",
            // The fixture answers on a direct address; the transport switches
            // default to off, and without this the app lands on "The transport
            // switches are off" instead of a conversation.
            "-mizarDirectConnection", "-mizarLocalNetworkRoute", "-mizarSkipSplash",
            "-mizarAccountFreshStart",
            // The fixture is on 127.0.0.1, which the real rule excludes from
            // "local"; without this the preview sheet correctly says the plan is
            // needed, and every test here measures the locked card. The flag is
            // Debug-only and is the LAN-unlocked UI's way in.
            "-mizarLocalNetwork",
            "-mizarAccountURL", Self.mockBaseURL,
            "-mizarSelectSession", "first",
            // Every test here measures a first look at a file, so the cache has
            // to start empty: it survives relaunches, and one run's downloaded
            // copy would answer the next run's open.
            "-mizarFreshPreviews",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        if openSessionInfo {
            // The drawer belongs to a gesture, which `simctl` cannot make: these
            // two arguments are the Debug way in, and they are the same pair the
            // screenshot tour uses.
            arguments += ["-mizarOpenTurnIndex", "-mizarSidePageSessionInfo"]
        }
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        dismissNamingIfPresented(app)
        return app
    }

    /// Make sure the requested conversation is on screen.
    ///
    /// `-mizarSelectSession` is applied after the first session-list read, so a
    /// test that starts before that read lands sits on the list.
    ///
    /// - Parameter app: the running app.
    private func openSessionIfNeeded(_ app: XCUIApplication) {
        // A cold launch spends several seconds on the welcome gate and the first
        // session read, and a five-second wait here was enough to fail one run in
        // three before the fixture had even answered.
        if app.textViews["composer.field"].waitForExistence(timeout: Self.patience) { return }

        let toggle = app.buttons["shell.sidebarToggle"]
        if toggle.waitForExistence(timeout: Self.patience), !app.buttons["sessions.new"].exists {
            toggle.tap()
        }
        let workspace = app.buttons["workspace./Users/you/projects/demo"]
        if workspace.waitForExistence(timeout: Self.patience), workspace.exists {
            workspace.tap()
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Mock session")).firstMatch
        if row.waitForExistence(timeout: Self.patience), row.isHittable {
            row.tap()
        }
        XCTAssertTrue(
            app.textViews["composer.field"].waitForExistence(timeout: Self.patience),
            "the fixture's conversation never opened",
        )
    }

    /// Wait out the one-time naming prompt, when the fixture shows it.
    ///
    /// - Parameter app: the running app.
    private func dismissNamingIfPresented(_ app: XCUIApplication) {
        // The fixture offers `rename.skip` ("Skip") and `rename.save`; the sheet
        // is modal, so leaving it up puts a dismiss region over everything the
        // test is about to look at.
        for identifier in ["rename.skip", "Not now"] {
            let button = app.buttons[identifier]
            if button.waitForExistence(timeout: Self.namingPatience), button.isHittable {
                button.tap()
                return
            }
        }
    }

    // MARK: - The mock host

    /// Turn the fixture's delivered file on or off.
    ///
    /// - Parameters:
    ///   - on: whether the first turn declares a file.
    ///   - file: which fixture: `md`, `code`, or `image`.
    private static func setMockDeliverables(_ on: Bool, file: String = "md") {
        _ = get("/deliverables?on=\(on ? 1 : 0)&file=\(file)")
    }

    /// Put the mock host's conversation back to its fixture.
    private static func resetMockHost() {
        _ = get("/reset?pending=0&running=0")
    }

    /// How many times the mock was asked for one method, in this process.
    ///
    /// - Parameter method: the wire method.
    /// - Returns: the count, or `-1` when the answer was unreadable.
    private static func methodCount(_ method: String) -> Int {
        guard let data = get("/loads"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return -1 }
        // The fixture reports two tables: every method, and the ones this
        // class's own machine answered. The primary one is the honest count here
        // -- a second machine's reads are not this preview's.
        let methods = (json["primaryMethods"] as? [String: Any]) ?? json
        let value = methods[method] as? NSNumber
        return value?.intValue ?? (methods[method] as? Int) ?? 0
    }

    /// One HTTP GET to this class's mock host.
    ///
    /// - Parameter path: the path.
    /// - Returns: the body, or `nil` when the host did not answer.
    private static func get(_ path: String) -> Data? {
        guard let url = URL(string: "\(mockBaseURL)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let semaphore = DispatchSemaphore(value: 0)
        var body: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            body = data
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 8)
        return body
    }
}
