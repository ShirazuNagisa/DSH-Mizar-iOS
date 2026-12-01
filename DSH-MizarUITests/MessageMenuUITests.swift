//
//  MessageMenuUITests.swift
//  DSH-MizarUITests
//
//  The held user bubble's menu, as the operator meets it: four actions and the
//  time the message was said.
//
//  Opened through `-mizarMessageMenuFixture` rather than a synthesized hold.
//  XCUITest's `press(forDuration:)` does not drive SwiftUI's long-press
//  recognizer inside this conversation's ScrollView (measured on iOS 27.2:
//  six press strategies, none fired), while the same hold works on a device --
//  so the menu's *contents* are what this test owns. The hold itself is the
//  unit of `UserBubble`, and the fixture exists for exactly that gap.
//

import XCTest

final class MessageMenuUITests: AppFlowTestBase {
    override class var mockPort: Int { MockPorts.port(for: String(describing: self)) }

    func testFixtureOpensTheMenu() {
        let app = launch(
            session: "first",
            language: "zh-Hans",
            pending: false,
            running: false,
            extraArguments: ["-mizarMessageMenuFixture"],
        )
        XCTAssertTrue(
            app.textViews["composer.field"].waitForExistence(timeout: 30),
            "the conversation did not open\n\(app.debugDescription)",
        )
        let card = app.descendants(matching: .any).matching(identifier: "message.menu").firstMatch
        let opened = card.waitForExistence(timeout: 20)
        XCTAssertTrue(opened, "the fixture did not open the menu\n\(app.debugDescription)")
        for identifier in ["message.menu.timestamp", "message.menu.copy",
                           "message.menu.edit", "message.menu.select", "message.menu.share"] {
            XCTAssertTrue(
                app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists,
                "\(identifier) is missing from the menu",
            )
        }
        // The card is up; nothing here asserts its look -- the snapshot suite
        // owns that -- only that every action the operator is offered exists.
        Thread.sleep(forTimeInterval: 1.0)
    }
}
