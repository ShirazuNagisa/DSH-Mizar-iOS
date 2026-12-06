//
//  MessageMenuUITests.swift
//  DSH-MizarUITests
//
//  The held user bubble's menu, as the operator meets it: the system's own
//  context menu with one localized action, 复制, and nothing else.
//
//  Driven by a real long press on the bubble, not by a fixture that opens the
//  menu for the test. That is now possible because the menu is UIKit's own
//  `UIContextMenuInteraction` (through SwiftUI's `.contextMenu`) rather than a
//  hand-written overlay with a hand-written long-press recognizer.
//
//  Two messages are covered in one method, because this class owns one test
//  method by contract and the second fixture is a relaunch, not a new case:
//
//    * the short prompt of the default conversation, held in place;
//    * turn 24's long Markdown prompt from `/reader?menuTall=1`, whose bubble
//      is genuinely taller than the whole screen and must be scaled down whole
//      by the system's preview rather than clipped or forced to one scale.
//

import XCTest

final class MessageMenuUITests: AppFlowTestBase {
    override class var mockPort: Int { MockPorts.port(for: String(describing: self)) }

    /// The two prompts, named by the text they carry.
    private let shortPrompt = "Refactor the parser and run the tests."
    private let tallPromptPrefix = "# 固定性能样本 24 user"

    func testLongPressOffersOnlyCopyAndCopiesTheRawText() {
        let app = launch(session: "first", language: "zh-Hans", pending: false, running: false)
        let field = app.textViews["composer.field"]
        XCTAssertTrue(
            field.waitForExistence(timeout: 30),
            "the conversation did not open\n\(app.debugDescription)",
        )

        // MARK: A short bubble: the menu goes wherever the system has room.

        // Identifier plus label, not label alone: the hidden right-hand turn
        // index draws this same prompt, so a bare label lookup matches two
        // elements and cannot say which one it holds.
        let short = userBubble(
            in: app,
            matching: "label == %@",
            shortPrompt,
        )
        XCTAssertTrue(reveal(short, in: app), "the short prompt is not on the page")
        XCTAssertTrue(
            short.identifier == "conversation.userMessage",
            "the found element is not the user bubble (\(short.debugDescription))",
        )
        // A bubble clipped by the top edge is scrolled into view by the system
        // menu itself, which this assertion would then call a page move.
        for _ in 0..<4 where short.frame.minY < 8 || short.frame.maxY > app.frame.maxY - 8 {
            if short.frame.minY < 8 { app.swipeDown() } else { app.swipeUp() }
        }
        let shortFrame = short.frame

        let copy = holdAndWaitForMenu(short, in: app, name: "short")
        attachScreenshot(named: "short")

        // Only the one localized action. The removed Edit/Select/Share rows
        // must not have survived in any language the menu could draw.
        for gone in ["编辑", "选择文本", "分享提示", "Edit", "Select Text", "Share Prompt"] {
            XCTAssertFalse(
                app.buttons[gone].exists,
                "\(gone) is still offered by the held message's menu",
            )
        }
        XCTAssertEqual(copy.label, "复制", "the menu action is not the localized one")

        // The system owns the dim and the dismissal. Tapping away must put the
        // menu and the dim back and leave the conversation where it was.
        dismissMenu(in: app)
        XCTAssertTrue(waitForMenuGone(copy), "tapping outside did not put the menu away")
        XCTAssertTrue(
            abs(short.frame.minY - shortFrame.minY) <= 1,
            "dismissing the menu moved the page (was \(shortFrame), now \(short.frame))",
        )

        // Holding the same bubble again opens the same menu: dismissal is not
        // a one-shot.
        let reopened = holdAndWaitForMenu(short, in: app, name: "short-again")
        XCTAssertEqual(reopened.label, "复制")

        // MARK: Copying puts the raw text on the pasteboard.

        reopened.tap()
        XCTAssertTrue(waitForMenuGone(reopened), "the menu stayed up after 复制")

        // Read the clipboard the way the operator does: paste it back into the
        // field. Asking UIPasteboard directly can pass on a simulator even when
        // the system would never offer the text, which is the part this copy
        // has to prove.
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.press(forDuration: 1.1)
        let paste = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ OR label == %@", "Paste", "粘贴"),
        ).firstMatch
        XCTAssertTrue(
            paste.waitForExistence(timeout: 5),
            "复制 left nothing the system Paste action can insert\n\(app.debugDescription)",
        )
        paste.tap()
        XCTAssertEqual(
            field.value as? String,
            shortPrompt,
            "复制 did not put the message's raw text on the pasteboard",
        )

        // MARK: A bubble taller than the screen: the system scales it whole.

        openTallFixture()
        app.terminate()
        app.launch()
        XCTAssertTrue(
            app.textViews["composer.field"].waitForExistence(timeout: 30),
            "the reader conversation did not open\n\(app.debugDescription)",
        )
        let tall = userBubble(
            in: app,
            matching: "label BEGINSWITH %@",
            tallPromptPrefix,
        )
        XCTAssertTrue(reveal(tall, in: app), "turn 24's prompt is not on the page")
        // The app's frame is the whole screen, including the bars and inset a
        // bubble can never use. A bubble taller than that is taller than any
        // viewport this phone can offer, which is the case the system preview
        // has to scale down.
        let screen = app.frame
        XCTAssertGreaterThan(
            tall.frame.height,
            screen.height,
            "the fixture prompt is only \(tall.frame.height) tall on a \(screen.height)-point screen",
        )
        let tallFrame = tall.frame

        // The system presses the centre of an element, and this bubble is
        // taller than the screen: its centre is offscreen even though its
        // bottom is on it. Hold the visible part instead, which is still the
        // real bubble an operator would touch.
        let visible = tallFrame.intersection(screen)
        XCTAssertFalse(
            visible.isNull || visible.isEmpty,
            "no part of the tall bubble is on screen (bubble \(tallFrame), screen \(screen))",
        )
        // The visible slice's middle can sit on the composer. The text the
        // operator can hold is near the top of that slice, clear of the field.
        let pressY = min(visible.maxY - 24, max(visible.minY + 36, screen.minY + 140))
        let tallPress = app.coordinate(withNormalizedOffset: CGVector(
            dx: (visible.midX - screen.minX) / screen.width,
            dy: (pressY - screen.minY) / screen.height,
        ))
        let tallCopy = holdAndWaitForMenu(at: tallPress, in: app, name: "tall")
        XCTAssertEqual(tallCopy.label, "复制")
        XCTAssertTrue(tallCopy.isHittable, "the tall bubble's menu landed outside the screen")
        attachScreenshot(named: "tall")

        dismissMenu(in: app)
        XCTAssertTrue(waitForMenuGone(tallCopy), "tapping outside did not put the tall menu away")
        XCTAssertTrue(
            abs(tall.frame.minY - tallFrame.minY) <= 1,
            "dismissing the tall menu moved the page (was \(tallFrame), now \(tall.frame))",
        )
    }

    // MARK: - The hold

    /// The one user bubble carrying this label, wherever the page has put it.
    ///
    /// Scoped by identifier before label: the same words are drawn in the
    /// hidden right-hand turn index, and a label-only query cannot tell the
    /// conversation from the index.
    private func userBubble(
        in app: XCUIApplication,
        matching format: String,
        _ argument: String,
    ) -> XCUIElement {
        // The predicate is built here, from a format string and one argument,
        // rather than passed in as an `NSPredicate`: the query API is
        // nonisolated and `NSPredicate` is not `Sendable`, so handing one across
        // that boundary is a concurrency error under Swift 6 (the file built
        // only while the module happened to be compiled incrementally).
        app.descendants(matching: .any)
            .matching(identifier: "conversation.userMessage")
            .matching(NSPredicate(format: format, argument))
            .firstMatch
    }

    /// Hold a bubble until the system menu is up, and hand back its copy row.
    ///
    /// A real `press`, not a menu trigger: this is the part the previous test
    /// could not exercise, and the part that proves the menu is attached to the
    /// bubble an operator actually touches.
    private func holdAndWaitForMenu(
        _ element: XCUIElement,
        in app: XCUIApplication,
        name: String,
    ) -> XCUIElement {
        element.press(forDuration: 1.0)
        return waitForMenu(in: app, name: name)
    }

    /// The same hold at a point, for a bubble whose centre is offscreen.
    private func holdAndWaitForMenu(
        at point: XCUICoordinate,
        in app: XCUIApplication,
        name: String,
    ) -> XCUIElement {
        point.press(forDuration: 1.0)
        return waitForMenu(in: app, name: name)
    }

    /// The one system menu action, once it is really there and can be tapped.
    private func waitForMenu(in app: XCUIApplication, name: String) -> XCUIElement {
        let copy = app.buttons["复制"]
        XCTAssertTrue(
            copy.waitForExistence(timeout: 10),
            "holding the \(name) bubble did not open the system menu\n\(app.debugDescription)",
        )
        // The menu is a system window; its row must be hittable before it is
        // measured or tapped. No sleep: this waits for the entrance itself.
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"),
            object: copy,
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [ready], timeout: 5),
            .completed,
            "the \(name) bubble's menu never became hittable",
        )
        return copy
    }

    /// Tap empty page away from the bubble and its menu.
    ///
    /// A user bubble is trailing-aligned, so the leading margin is the one
    /// place a tap is certainly not on the bubble, an attachment, or a control.
    private func dismissMenu(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.35)).tap()
    }

    /// Wait until the menu's action is no longer on screen.
    private func waitForMenuGone(_ copy: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: copy,
        )
        return XCTWaiter().wait(for: [gone], timeout: 10) == .completed
    }

    // MARK: - Fixtures

    /// Point the mock host at its dedicated tall-prompt conversation.
    ///
    /// The default conversation's prompts are all short. `/reader?menuTall=1`
    /// alone selects the 24-turn Markdown fixture and replaces turn 24's user
    /// prompt with one far taller than any phone screen, so the hold has a
    /// genuine tall case to scale -- and Markdown, which is the case where the
    /// bubble used to compete with system text selection.
    private func openTallFixture() {
        let answered = DispatchSemaphore(value: 0)
        let box = Box()
        let request = URLSession.shared.dataTask(
            with: URL(string: "http://\(Self.mockHost):\(Self.mockPort)/reader?menuTall=1")!,
        ) { _, response, _ in
            box.value = (response as? HTTPURLResponse)?.statusCode
            answered.signal()
        }
        request.resume()
        XCTAssertEqual(answered.wait(timeout: .now() + 5), .success, "the reader fixture request timed out")
        XCTAssertEqual(box.value, 200, "the mock host refused the reader fixture")
    }

    /// Keep a screenshot in the result bundle for the report.
    private func attachScreenshot(named name: String) {
        // The menu is a system window; only the screen's own screenshot holds
        // it, not the app's window alone.
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
