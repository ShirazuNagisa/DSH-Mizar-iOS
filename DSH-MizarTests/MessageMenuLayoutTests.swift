//
//  MessageMenuLayoutTests.swift
//  DSH-MizarTests
//
//  The arithmetic behind a held message: where the lifted bubble lands, how far
//  it shrinks, and which side the menu takes. No screen is involved, so these
//  are the cases an operator would otherwise have to hold a bubble to check:
//  the middle of the page, both edges, and a message longer than the screen.
//
//  The card's own measurements are asserted here too: four 38-point rows and
//  the 26-point timestamp line make 194, and a menu that grows past that no
//  longer fits the room the placement arithmetic assumes.
//

import CoreGraphics
import Foundation
import Testing
@testable import DSH_Mizar

struct MessageMenuLayoutTests {
    private let container = CGRect(x: 0, y: 0, width: 402, height: 760)

    private var scaled: CGFloat { MessageMenuLayout.liftedScale }

    /// The card is four rows and a dated line, and the layout constant says so.
    @Test func menuIsFourRowsAndATimestamp() {
        #expect(MessageMenuLayout.rowHeight == 38)
        #expect(MessageMenuLayout.menuWidth == 248)
        #expect(MessageMenuLayout.timestampTop == 10)
        #expect(MessageMenuLayout.timestampHeight == 26)
        #expect(MessageMenuLayout.timestampBottom == 6)
        #expect(MessageMenuLayout.menuSize.height
            == MessageMenuLayout.timestampTop + MessageMenuLayout.timestampHeight
                + MessageMenuLayout.timestampBottom + 4 * MessageMenuLayout.rowHeight)
        #expect(MessageMenuLayout.menuSize == CGSize(width: 248, height: 194))
    }

    /// A short bubble in the middle: it shrinks, keeps its trailing edge, and
    /// the menu goes above it.
    @Test func centredBubbleShrinksToTheLiftedScaleAndTakesTheMenuAbove() {
        let source = CGRect(x: 100, y: 300, width: 285, height: 80)
        let layout = MessageMenuLayout.place(source: source, container: container)

        #expect(layout.scale == scaled)
        #expect(layout.placement == .above)
        #expect(abs(layout.bubbleOrigin.x - (source.maxX - source.width * scaled)) < 0.0001)
        #expect(abs(layout.bubbleOrigin.y - (source.midY - source.height * scaled / 2)) < 0.0001)
        #expect(layout.menuOrigin.y + MessageMenuLayout.menuSize.height
            == layout.bubbleOrigin.y - MessageMenuLayout.gap)
        #expect(MessageMenuLayout.liftedScale < 1)
    }

    /// A bubble near the top: there is no room above it, so the menu goes
    /// below and the bubble stays where it was.
    @Test func topBubbleTakesTheMenuBelow() {
        let layout = MessageMenuLayout.place(
            source: CGRect(x: 100, y: 20, width: 285, height: 60),
            container: container,
        )

        #expect(layout.placement == .below)
        #expect(abs(layout.bubbleOrigin.y - (50 - 60 * scaled / 2)) < 0.0001)
        #expect(layout.menuOrigin.y == layout.bubbleOrigin.y + 60 * scaled + MessageMenuLayout.gap)
    }

    /// A bubble near the bottom: the menu has room above it.
    @Test func bottomBubbleTakesTheMenuAbove() {
        let layout = MessageMenuLayout.place(
            source: CGRect(x: 100, y: 640, width: 285, height: 100),
            container: container,
        )

        #expect(layout.placement == .above)
        #expect(layout.menuOrigin.y >= container.minY)
        #expect(layout.menuOrigin.y + MessageMenuLayout.menuSize.height <= container.maxY)
    }

    /// A message longer than the screen: it shrinks further than the lifted
    /// scale, and both stay inside the container.
    @Test func tallerThanTheContainerShrinksToFitAndStaysInside() {
        let source = CGRect(x: 100, y: -200, width: 285, height: 1600)
        let layout = MessageMenuLayout.place(source: source, container: container)

        let expected = (container.height - 2 * MessageMenuLayout.margin
            - MessageMenuLayout.menuSize.height - MessageMenuLayout.gap) / source.height
        #expect(abs(layout.scale - expected) < 0.0001)
        #expect(layout.scale < MessageMenuLayout.liftedScale)

        // The menu, inside the container's side margins.
        #expect(layout.menuOrigin.x >= container.minX + MessageMenuLayout.sideMargin)
        #expect(layout.menuOrigin.x + MessageMenuLayout.menuSize.width
            <= container.maxX - MessageMenuLayout.sideMargin)
        #expect(layout.menuOrigin.y >= container.minY)
        #expect(layout.menuOrigin.y + MessageMenuLayout.menuSize.height <= container.maxY)

        // The lifted bubble, inside the container's margins.
        let height = source.height * layout.scale
        #expect(layout.bubbleOrigin.y >= container.minY + MessageMenuLayout.margin)
        #expect(layout.bubbleOrigin.y + height <= container.maxY - MessageMenuLayout.margin)
    }

    /// A bubble at the trailing edge: the menu's right edge lines up with the
    /// bubble's, and never spills past the screen margin.
    @Test func trailingBubbleClampsTheMenuToTheRightMargin() {
        let source = CGRect(x: 120, y: 320, width: 266, height: 60)
        let layout = MessageMenuLayout.place(source: source, container: container)

        #expect(layout.menuOrigin.x == container.maxX - MessageMenuLayout.sideMargin - MessageMenuLayout.menuSize.width)
        #expect(layout.menuOrigin.x + MessageMenuLayout.menuSize.width
            == container.maxX - MessageMenuLayout.sideMargin)
        // The copy's own right edge is the bubble's, not the menu's.
        #expect(abs(layout.bubbleOrigin.x + source.width * layout.scale - source.maxX) < 0.0001)
    }

    /// A bubble at the leading edge: the menu is pushed in to the left margin
    /// instead of hanging off the screen.
    @Test func leadingBubbleClampsTheMenuToTheLeftMargin() {
        let source = CGRect(x: 0, y: 320, width: 120, height: 60)
        let layout = MessageMenuLayout.place(source: source, container: container)

        #expect(layout.menuOrigin.x == container.minX + MessageMenuLayout.sideMargin)
    }

    // MARK: - The timestamp

    private var shanghaiCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        shanghaiCalendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute),
        )!
    }

    @Test func timestampSaysTodayYesterdayOrADate() {
        let now = date(2026, 12, 2, 9, 5)
        let zh = Locale(identifier: "zh_CN")

        #expect(MessageMenuTimestamp.text(
            for: date(2026, 12, 2, 8, 10), now: now, calendar: shanghaiCalendar, locale: zh,
        ) == "今天 08:10")
        #expect(MessageMenuTimestamp.text(
            for: date(2026, 12, 1, 22, 26), now: now, calendar: shanghaiCalendar, locale: zh,
        ) == "昨天 22:26")
        #expect(MessageMenuTimestamp.text(
            for: date(2026, 11, 28, 22, 26), now: now, calendar: shanghaiCalendar, locale: zh,
        ) == "11月28日 22:26")
    }

    @Test func timestampFollowsTheLocale() {
        let now = date(2026, 12, 2, 9, 5)
        let en = Locale(identifier: "en_US")

        #expect(MessageMenuTimestamp.text(
            for: date(2026, 12, 2, 8, 10), now: now, calendar: shanghaiCalendar, locale: en,
        ) == "Today 08:10")
        #expect(MessageMenuTimestamp.text(
            for: date(2026, 12, 1, 22, 26), now: now, calendar: shanghaiCalendar, locale: en,
        ) == "Yesterday 22:26")
        #expect(MessageMenuTimestamp.text(
            for: date(2026, 11, 28, 22, 26), now: now, calendar: shanghaiCalendar, locale: en,
        ) == "Nov 28 22:26")
    }
}
