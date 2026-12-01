//
//  MessageMenuSnapshotTests.swift
//  DSH-MizarTests
//
//  The held message's menu: a timestamp and four actions on glass at its own
//  fixed size.
//
//  The card carries no environment beyond the locale, so the snapshot is the
//  whole of what the operator sees when a bubble is held -- copy, edit, select
//  and share under the message's own time. Its size is fixed by the layout
//  arithmetic (`MessageMenuLayout.menuSize`), and the render is checked at that
//  size so a row that grows or a padding that drifts is a failure here rather
//  than a menu that no longer fits the screen.
//

import SwiftUI
import Testing
@testable import DSH_Mizar

@MainActor
struct MessageMenuSnapshotTests {
    @Test func messageMenuCard() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // Fixed instants: the render must not move with the day it is recorded.
        let now = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 2, hour: 9, minute: 5,
        ))!
        let said = calendar.date(from: DateComponents(
            year: 2026, month: 11, day: 28, hour: 22, minute: 26,
        ))!

        let card = MessageMenuCard(
            date: said,
            now: now,
            onCopy: {},
            onEdit: {},
            onSelect: {},
            onShare: {},
        )
        .frame(
            width: MessageMenuLayout.menuSize.width,
            height: MessageMenuLayout.menuSize.height,
        )

        let snapshot = try SnapshotHarness.assertSnapshot(
            of: card,
            named: "MessageMenu-card",
            size: MessageMenuLayout.menuSize,
        )
        #expect(snapshot.pixelWidth == 496)
        #expect(snapshot.pixelHeight == 388)
    }
}
