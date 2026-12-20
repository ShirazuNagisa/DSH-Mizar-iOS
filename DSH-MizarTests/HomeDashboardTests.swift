//
//  HomeDashboardTests.swift
//  DSH-MizarTests
//
//  The year's geometry, the figures the host's rows fold into, and the marks
//  on the way back into a conversation.
//
//  The finger and the squares share `UsageHeatmapGeometry`, so a point can be
//  checked without a gesture. The page itself is a `ScrollView`, which
//  ImageRenderer does not draw; the card and the recent group are what paint.
//

import MizarKit
import SwiftUI
import UIKit
import Testing
@testable import DSH_Mizar

@MainActor
struct HomeDashboardTests {
    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 1
        return calendar
    }

    private func date(_ iso: String) -> Date {
        let calendar = calendar()
        return UsageHeatmapModel.date(from: iso, calendar: calendar)!
    }

    @Test("a point lands on the square the grid drew, and a gap snaps forward at its midpoint")
    func geometryHitsTheDrawnSquare() {
        let side = UsageHeatmapGeometry.cellSide(width: 800, columnCount: 10)
        #expect(side == 9)
        #expect(UsageHeatmapGeometry.gridHeight(side: side) == 75)

        let rows = Array(repeating: 7, count: 10)
        expectCell(
            at: CGPoint(x: 4.5, y: 4.5),
            width: 800,
            columnCount: 10,
            rowCounts: rows,
            column: 0,
            row: 0,
        )
        expectCell(
            at: CGPoint(x: 15.5, y: 37.5),
            width: 800,
            columnCount: 10,
            rowCounts: rows,
            column: 1,
            row: 3,
        )

        #expect(UsageHeatmapGeometry.index(along: 9.2, side: 9, count: 10) == 0)
        #expect(UsageHeatmapGeometry.index(along: 10, side: 9, count: 10) == 1)
        #expect(UsageHeatmapGeometry.index(along: 10.2, side: 9, count: 10) == 1)
        #expect(UsageHeatmapGeometry.index(along: 109, side: 9, count: 10) == nil)
        #expect(UsageHeatmapGeometry.index(along: 76, side: 9, count: 7) == nil)

        expectCell(at: CGPoint(x: -1, y: 1), width: 800, columnCount: 10, rowCounts: rows, column: nil, row: nil)
        expectCell(
            at: CGPoint(x: 15.5, y: 4.5),
            width: 800,
            columnCount: 2,
            rowCounts: [7, 2],
            column: 1,
            row: 0,
        )
        expectCell(
            at: CGPoint(x: 15.5, y: 37.5),
            width: 800,
            columnCount: 2,
            rowCounts: [7, 2],
            column: nil,
            row: nil,
        )
        expectCell(at: .zero, width: 0, columnCount: 10, rowCounts: rows, column: nil, row: nil)
    }

    private func expectCell(
        at point: CGPoint,
        width: CGFloat,
        columnCount: Int,
        rowCounts: [Int],
        column: Int?,
        row: Int?,
    ) {
        let hit = UsageHeatmapGeometry.cellIndex(
            at: point,
            width: width,
            columnCount: columnCount,
            rowCounts: rowCounts,
        )
        #expect(hit?.column == column)
        #expect(hit?.row == row)
    }

    @Test("14 December 2026 is the Monday of the second week in a Sunday-first window")
    func calendarPlacesDecemberTheFourteenth() {
        let calendar = calendar()
        let model = UsageHeatmapModel.make(
            days: [UsageDay(date: "2026-12-14", messages: 4, inputTokens: 10, outputTokens: 5)],
            span: 7,
            today: date("2026-12-16"),
            calendar: calendar,
        )
        #expect(model.columns.count == 2)
        #expect(model.columns[0].count == 7)
        #expect(model.columns[0][0].date == "2026-12-06")
        #expect(model.columns[1][1].date == "2026-12-14")
        #expect(model.columns[1][1].day?.messages == 4)
        #expect(model.rowCounts == [7, 4])

        let english = UsageHeatmapModel.shortDateLabel(
            "2026-12-14",
            calendar: calendar,
            locale: Locale(identifier: "en_US"),
        )
        #expect(english == "Dec 14")
        let chinese = UsageHeatmapModel.shortDateLabel(
            "2026-12-14",
            calendar: calendar,
            locale: Locale(identifier: "zh_Hans_CN"),
        )
        #expect(chinese.contains("12"))
        #expect(chinese.contains("14"))
        #expect(chinese.contains("月"))
    }

    @Test("the year card folds the host's rows the way the home UI test reads them")
    func figuresMatchTheFixture() {
        let overview = UsageOverview(sessions: 3, days: [
            UsageDay(
                date: "2026-10-31",
                messages: 12,
                inputTokens: 1200,
                outputTokens: 800,
                hours: hours([10: 5, 14: 7]),
                models: [ModelUsage(model: "deepseek-v4.1", messages: 12, inputTokens: 1200, outputTokens: 800)],
            ),
            UsageDay(
                date: "2026-11-01",
                messages: 8,
                inputTokens: 600,
                outputTokens: 400,
                hours: hours([14: 8]),
                models: [ModelUsage(model: "deepseek-v4.1", messages: 8, inputTokens: 600, outputTokens: 400)],
            ),
        ])
        let figures = HomeUsageFigures.make(overview: overview, loading: false)
        #expect(figures.sessions == 3.formatted())
        #expect(figures.messagesLabel.contains("20"))
        #expect(figures.activeDaysLabel.contains("2"))
        #expect(figures.tokens == 3000.formatted())
        #expect(figures.busiestHour == "14:00")
        #expect(figures.topModel == "deepseek-v4.1")

        let empty = HomeUsageFigures.make(overview: nil, loading: false)
        #expect(empty.sessions == "—")
        let loading = HomeUsageFigures.make(overview: nil, loading: true)
        #expect(loading.tokens == "…")
        #expect(HomeUsageFigures.busiestHour(in: UsageOverview(sessions: 0, days: [])) == "—")
        #expect(HomeUsageFigures.topModel(in: UsageOverview(sessions: 0, days: [])) == "—")
    }

    @Test("a session id's prefix names the mark, and the folder names the workspace")
    func sessionMarkReadsThePrefix() {
        #expect(HomeSessionMark.engine(sessionId: "claude:abc", fallback: .dsh) == .claude)
        #expect(HomeSessionMark.engine(sessionId: "codex:abc", fallback: .dsh) == .codex)
        #expect(HomeSessionMark.engine(sessionId: "opencode:abc", fallback: .dsh) == .opencode)
        #expect(HomeSessionMark.engine(sessionId: "grok:abc", fallback: .dsh) == .grok)
        #expect(HomeSessionMark.engine(sessionId: "antigravity:abc", fallback: .dsh) == .antigravity)
        #expect(HomeSessionMark.engine(sessionId: "dsh:abc", fallback: .claude) == .dsh)
        #expect(HomeSessionMark.engine(sessionId: "plain", fallback: .grok) == .grok)
        #expect(HomeSessionMark.engine(sessionId: ":abc", fallback: .dsh) == .dsh)
        #expect(HomeSessionMark.engine(sessionId: "nope:abc", fallback: .codex) == .codex)

        #expect(HomeSessionMark.workspaceName(cwd: "/Users/me/DSH-Mizar") == "DSH-Mizar")
        #expect(HomeSessionMark.workspaceName(cwd: "/") == nil)
        #expect(HomeSessionMark.workspaceName(cwd: ".") == nil)
        #expect(HomeSessionMark.workspaceName(cwd: "") == nil)
        #expect(HomeSessionMark.workspaceName(cwd: nil) == nil)
    }

    @Test("the home page keeps the identifiers the UI suite queries")
    func sourceKeepsTheHomeContract() throws {
        try AppSourceContract.expectFragments(
            [
                ".accessibilityIdentifier(\"home.computer\")",
                ".accessibilityIdentifier(\"home.recent.title\")",
                ".accessibilityIdentifier(\"home.status.pill\")",
                "HomeYearCard(",
                "HomeRecentCard(",
                "HomeInsightsBento(",
                "HomeNewSessionMorphOverlay()",
                "padding(.horizontal, 16)",
                ".scrollIndicators(.hidden)",
                ".scrollBounceBehavior(.basedOnSize)",
                "Pick up where you left off",
            ],
            in: "DSH-Mizar/Views/Shell/HomeView.swift",
            describing: "the home page",
        )
        try AppSourceContract.expectFragments(
            [
                ".accessibilityIdentifier(\"home.reading.Active days\")",
                ".accessibilityIdentifier(\"home.reading.Messages\")",
                ".accessibilityIdentifier(\"home.heatmap\")",
                ".accessibilityIdentifier(\"home.lastSession\")",
                "DragGesture(minimumDistance: 0)",
                "scaleEffect(selected ? 1.35 : 1)",
                "AgentMark(engine: engine, size: 18)",
                "AgentMark(engine: engine, size: 16)",
                "HomeHeatmapRange",
                "monthLabels(",
            ],
            in: "DSH-Mizar/Views/Shell/HomeDashboard.swift",
            describing: "the year card",
        )
        try AppSourceContract.expectFragments(
            [
                ".accessibilityIdentifier(\"home.readings\")",
                ".accessibilityIdentifier(\"home.reading.Sessions\")",
                ".accessibilityIdentifier(\"home.reading.Busiest hour\")",
                ".accessibilityIdentifier(\"home.reading.Top model\")",
                ".accessibilityIdentifier(\"home.running.card\")",
                ".accessibilityIdentifier(\"home.bento.rhythm\")",
                ".accessibilityIdentifier(\"home.bento.models\")",
                ".accessibilityIdentifier(\"home.newSession\")",
                "HomeHourlyRhythmChart",
                "OutsideWindowTouchObserver",
            ],
            in: "DSH-Mizar/Views/Shell/HomeInsightsCards.swift",
            describing: "the home insight cards",
        )
        let paths = [
            "DSH-Mizar/Views/Shell/HomeView.swift",
            "DSH-Mizar/Views/Shell/HomeDashboard.swift",
            "DSH-Mizar/Views/Shell/HomeInsightsCards.swift",
        ]
        for path in paths {
            let text = try AppSourceContract.text(at: path)
            #expect(!text.contains("arrow.uturn.backward"), "\(path) still draws the generic back arrow")
        }
        let combined = try paths.map { try AppSourceContract.text(at: $0) }.joined(separator: "\n")
        for identifier in [
            "home.computer",
            "home.recent.title",
            "home.readings",
            "home.reading.Active days",
            "home.reading.Messages",
            "home.heatmap",
            "home.lastSession",
            "home.reading.Sessions",
            "home.reading.Busiest hour",
            "home.reading.Top model",
        ] {
            #expect(
                combined.contains(".accessibilityIdentifier(\"\(identifier)\")"),
                "the home UI contract lost \(identifier)",
            )
        }
        let home = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/HomeView.swift")
        #expect(!home.contains("ClassicHomePage(") && !home.contains("designStyle"))
    }

    @Test("the insights fold 24 hours, three models, tokens and the streak from the host rows")
    func insightsFoldTheHistory() {
        let overview = UsageOverview(sessions: 5, days: [
            UsageDay(
                date: "2026-12-14",
                messages: 4,
                inputTokens: 100,
                outputTokens: 50,
                hours: hours([10: 3, 14: 7]),
                models: [
                    ModelUsage(model: "provider/deepseek-v4.1", messages: 3, inputTokens: 70, outputTokens: 35),
                    ModelUsage(model: "gpt-mini", messages: 1, inputTokens: 30, outputTokens: 15),
                ],
            ),
            UsageDay(
                date: "2026-12-15",
                messages: 6,
                inputTokens: 200,
                outputTokens: 80,
                hours: hours([9: 2, 14: 5]),
                models: [
                    ModelUsage(model: "provider/deepseek-v4.1", messages: 4, inputTokens: 120, outputTokens: 50),
                    ModelUsage(model: "claude-sonnet", messages: 2, inputTokens: 80, outputTokens: 30),
                ],
            ),
            UsageDay(
                date: "2026-12-16",
                messages: 10,
                inputTokens: 300,
                outputTokens: 70,
                hours: hours([9: 1]),
                models: [
                    ModelUsage(model: "gpt-mini", messages: 3, inputTokens: 100, outputTokens: 25),
                    ModelUsage(model: "claude-sonnet", messages: 1, inputTokens: 100, outputTokens: 20),
                    ModelUsage(model: "other-model", messages: 2, inputTokens: 100, outputTokens: 25),
                ],
            ),
        ])
        let insights = HomeInsightsData.make(
            overview: overview,
            today: date("2026-12-16"),
            calendar: calendar(),
        )
        #expect(insights.hourlyBuckets.count == 24)
        #expect(insights.hourlyBuckets[14] == 12)
        #expect(insights.hourlyBuckets[9] == 3)
        #expect(insights.peakHour == 14)
        #expect(insights.inputTokens == 600)
        #expect(insights.outputTokens == 200)
        #expect(insights.currentStreakDays == 3)
        #expect(insights.topModels.count == 3)
        #expect(insights.topModels.map(\.messages) == [7, 4, 3])
        #expect(insights.topModels.first?.displayName == "deepseek-v4.1")
        #expect(abs((insights.topModels.first?.share ?? 0) - 7.0 / 16.0) < 0.0001)
        #expect(abs(insights.topModels.map(\.share).reduce(0, +) - 14.0 / 16.0) < 0.0001)

        let yesterday = HomeInsightsData.make(
            overview: UsageOverview(sessions: 1, days: [
                UsageDay(date: "2026-12-14", messages: 1, inputTokens: 1, outputTokens: 1),
                UsageDay(date: "2026-12-15", messages: 1, inputTokens: 1, outputTokens: 1),
            ]),
            today: date("2026-12-16"),
            calendar: calendar(),
        )
        #expect(yesterday.currentStreakDays == 2)

        let broken = HomeInsightsData.make(
            overview: UsageOverview(sessions: 1, days: [
                UsageDay(date: "2026-12-14", messages: 1, inputTokens: 1, outputTokens: 1),
                UsageDay(date: "2026-12-16", messages: 1, inputTokens: 1, outputTokens: 1),
            ]),
            today: date("2026-12-16"),
            calendar: calendar(),
        )
        #expect(broken.currentStreakDays == 1)

        let stale = HomeInsightsData.make(
            overview: UsageOverview(sessions: 1, days: [
                UsageDay(date: "2026-12-10", messages: 1, inputTokens: 1, outputTokens: 1),
            ]),
            today: date("2026-12-16"),
            calendar: calendar(),
        )
        #expect(stale.currentStreakDays == 0)
        #expect(HomeInsightsData.make(overview: nil).topModels.isEmpty)
        #expect(HomeInsightsData.make(overview: nil).hourlyBuckets.count == 24)
    }

    @Test("compact token labels and short model names stay tidy")
    func compactFiguresFormat() {
        #expect(HomeInsightsData.compactTokens(0) == "0")
        #expect(HomeInsightsData.compactTokens(842) == "842")
        #expect(HomeInsightsData.compactTokens(1_000) == "1K")
        #expect(HomeInsightsData.compactTokens(12_400) == "12.4K")
        #expect(HomeInsightsData.compactTokens(999_000) == "999K")
        #expect(HomeInsightsData.compactTokens(1_200_000) == "1.2M")
        #expect(HomeInsightsData.compactTokens(14_000_000) == "14M")
        #expect(HomeInsightsData.shortModelName("opencode-go/deepseek-v4.1") == "deepseek-v4.1")
        #expect(HomeInsightsData.shortModelName("deepseek-v4.1") == "deepseek-v4.1")
        #expect(HomeInsightsData.shortModelName("vendor/family/model") == "model")
    }

    @Test("heatmap ranges keep their geometry and month ticks never crowd")
    func rangesAndMonthLabels() {
        #expect(HomeHeatmapRange.allCases.map(\.days) == [112, 182, 371])
        #expect(HomeHeatmapRange.allCases.first == .quarter)
        #expect(HomeHeatmapRange.quarter.maxCellSide == 20)
        #expect(HomeHeatmapRange.quarter.gap == 4)
        #expect(HomeHeatmapRange.halfYear.days == 182)
        #expect(HomeHeatmapRange.halfYear.maxCellSide == 14)
        #expect(HomeHeatmapRange.halfYear.gap == 3)
        #expect(HomeHeatmapRange.year.days == 371)
        #expect(HomeHeatmapRange.year.maxCellSide == 9)
        #expect(HomeHeatmapRange.year.gap == 2)

        #expect(UsageHeatmapGeometry.cellSide(width: 800, columnCount: 10, gap: 3.5, maxSide: 15) == 15)
        #expect(UsageHeatmapGeometry.gridHeight(side: 15, gap: 3.5) == 126)
        #expect(UsageHeatmapGeometry.index(along: 16.5, side: 15, count: 10, gap: 3.5) == 0)
        #expect(UsageHeatmapGeometry.index(along: 18, side: 15, count: 10, gap: 3.5) == 1)

        let model = UsageHeatmapModel.make(
            days: [],
            span: HomeHeatmapRange.quarter.days,
            today: date("2026-12-16"),
            calendar: calendar(),
        )
        let english = model.monthLabels(
            calendar: calendar(),
            locale: Locale(identifier: "en_US"),
        )
        #expect(!english.isEmpty)
        #expect(english.contains { $0.title == "Dec" })
        #expect(zip(english, english.dropFirst()).allSatisfy { $0.column + 3 <= $1.column })
        let chinese = model.monthLabels(
            calendar: calendar(),
            locale: Locale(identifier: "zh_Hans_CN"),
        )
        #expect(!chinese.isEmpty)
        #expect(chinese.allSatisfy { $0.title.contains("月") })
        let spaced = model.monthLabels(
            calendar: calendar(),
            locale: Locale(identifier: "en_US"),
            minColumnGap: 5,
        )
        #expect(zip(spaced, spaced.dropFirst()).allSatisfy { $0.column + 5 <= $1.column })
    }

    private func hours(_ pairs: [Int: Int]) -> [Int] {
        var buckets = Array(repeating: 0, count: 24)
        for (hour, count) in pairs { buckets[hour] = count }
        return buckets
    }
}

@MainActor
struct HomeDashboardRenderingTests {
    @Test("the year card and the recent group paint")
    func cardsPaint() throws {
        let overview = UsageOverview(sessions: 3, days: [
            UsageDay(
                date: "2026-12-14",
                messages: 4,
                inputTokens: 80,
                outputTokens: 20,
                hours: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4],
                models: [ModelUsage(model: "deepseek-v4.1", messages: 4, inputTokens: 80, outputTokens: 20)],
            ),
        ])
        let year = try SnapshotHarness.render(
            HomeYearCard(overview: overview, loading: false, span: 28)
                .padding(16),
            size: CGSize(width: 360, height: 420),
            scale: 2,
        )
        #expect(inkPixels(of: year) > 400, "the year card painted \(inkPixels(of: year)) ink pixels")

        let recent = try SnapshotHarness.render(
            HomeRecentCard(
                sessions: [
                    session("claude:one", title: "Fix the heatmap", cwd: "/work/DSH-Mizar"),
                    session("grok:two", title: "Appearance", cwd: nil),
                ],
                titles: [:],
                fallbackEngine: .dsh,
                open: { _ in },
            )
            .padding(16),
            size: CGSize(width: 360, height: 220),
            scale: 2,
        )
        #expect(inkPixels(of: recent) > 200, "the recent card painted \(inkPixels(of: recent)) ink pixels")
    }

    @Test("the bento readings and the running card paint")
    func bentoAndRunningPaint() throws {
        let overview = UsageOverview(sessions: 3, days: [
            UsageDay(
                date: "2026-12-14",
                messages: 4,
                inputTokens: 1_200,
                outputTokens: 800,
                hours: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 7],
                models: [
                    ModelUsage(model: "deepseek-v4.1", messages: 3, inputTokens: 900, outputTokens: 600),
                    ModelUsage(model: "claude-sonnet", messages: 1, inputTokens: 300, outputTokens: 200),
                ],
            ),
        ])
        let figures = HomeUsageFigures.make(overview: overview, loading: false)
        let insights = HomeInsightsData.make(overview: overview)
        let bento = try SnapshotHarness.render(
            HomeInsightsBento(
                overview: overview,
                loading: false,
                figures: figures,
                insights: insights,
            )
            .padding(16),
            size: CGSize(width: 360, height: 220),
            scale: 2,
        )
        #expect(inkPixels(of: bento) > 400, "the bento painted \(inkPixels(of: bento)) ink pixels")

        let running = try SnapshotHarness.render(
            HomeRunningCard(
                sessions: [
                    session(
                        "claude:running",
                        title: "Ship the redesign",
                        cwd: "/work/DSH-Mizar",
                        running: true,
                    ),
                ],
                titles: [:],
                fallbackEngine: .dsh,
                open: { _ in },
            )
            .padding(16),
            size: CGSize(width: 360, height: 180),
            scale: 2,
        )
        #expect(inkPixels(of: running) > 200, "the running card painted \(inkPixels(of: running)) ink pixels")
    }

    private func session(
        _ id: String,
        title: String,
        cwd: String?,
        running: Bool = false,
    ) -> SessionRow {
        SessionRow(
            sessionId: id,
            updatedAt: Date().timeIntervalSince1970 * 1000 - 180_000,
            running: running,
            blank: false,
            agentAvailable: true,
            cwd: cwd,
            title: title,
        )
    }
}

/// Pixels that are not the white paper the harness draws on.
private func inkPixels(of image: UIImage) -> Int {
    guard let cg = image.cgImage else { return 0 }
    let width = cg.width
    let height = cg.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return 0 }
    var ink = 0
    for index in stride(from: 0, to: bytes.count, by: 4) {
        if bytes[index] < 245 || bytes[index + 1] < 245 || bytes[index + 2] < 245 { ink += 1 }
    }
    return ink
}
