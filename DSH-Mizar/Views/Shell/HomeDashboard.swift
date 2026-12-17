//
//  HomeDashboard.swift
//  DSH-Mizar
//
//  The home page's year, and the way back into the last conversations.
//
//  The year is one card. The total sits above a column of weeks; a finger on a
//  square reads that day in the same place, and letting go returns to the year.
//  Under the card, the recent conversations share one rounded group. Each row
//  carries the agent's own mark, read from the session id and, failing that,
//  from the agent the phone is talking to.
//

import SwiftUI
import MizarKit

// MARK: - Geometry

/// The heatmap's geometry, shared by the drawing and the finger.
///
/// A point maps to a column and a row with the same side, gap and cap the
/// squares are drawn with. A point in a gap snaps to the nearer square, so a
/// drag does not flicker on the two points of air between days. A point past
/// the last square — the slack when the squares are capped — misses.
enum UsageHeatmapGeometry {
    static let gap: CGFloat = 2
    static let maxSide: CGFloat = 9
    static let minSide: CGFloat = 2.5
    static let rows = 7

    /// The square's edge for a grid of `columnCount` columns in `width`.
    static func cellSide(width: CGFloat, columnCount: Int) -> CGFloat {
        let across = CGFloat(max(columnCount, 1))
        let raw = (width - gap * (across - 1)) / across
        return min(maxSide, max(minSide, raw))
    }

    /// The height of `rows` squares and the gaps between them.
    static func gridHeight(side: CGFloat, rows: Int = rows) -> CGFloat {
        let count = CGFloat(max(rows, 1))
        return count * side + gap * (count - 1)
    }

    /// The centre of one square, in the grid's own coordinates.
    static func center(column: Int, row: Int, side: CGFloat) -> CGPoint {
        let pitch = side + gap
        return CGPoint(x: CGFloat(column) * pitch + side / 2, y: CGFloat(row) * pitch + side / 2)
    }

    /// The square under `point`, or `nil` when the point is outside the drawn grid.
    ///
    /// - Parameters:
    ///   - point: a location in the grid's top-leading coordinates.
    ///   - width: the width the squares were laid out in.
    ///   - columnCount: how many week columns were drawn.
    ///   - rowCounts: how many days each column actually has. A short last week
    ///     misses below its last day.
    static func cellIndex(
        at point: CGPoint,
        width: CGFloat,
        columnCount: Int,
        rowCounts: [Int],
    ) -> (column: Int, row: Int)? {
        guard columnCount > 0, width > 0, point.x >= 0, point.y >= 0 else { return nil }
        let side = cellSide(width: width, columnCount: columnCount)
        guard let column = index(along: point.x, side: side, count: columnCount) else { return nil }
        guard let row = index(along: point.y, side: side, count: rows) else { return nil }
        guard column < rowCounts.count, row < rowCounts[column] else { return nil }
        return (column, row)
    }

    /// The cell index along one axis, snapping a point in the gap to the nearer cell.
    ///
    /// The exact midpoint of a gap belongs to the next cell.
    static func index(along location: CGFloat, side: CGFloat, count: Int) -> Int? {
        guard count > 0, side > 0, location >= 0 else { return nil }
        let extent = CGFloat(count) * side + CGFloat(max(0, count - 1)) * gap
        guard location <= extent + 0.001 else { return nil }
        let pitch = side + gap
        var slot = Int(location / pitch)
        if slot >= count { slot = count - 1 }
        if slot < 0 { return nil }
        let into = location - CGFloat(slot) * pitch
        if into <= side || slot == count - 1 {
            return slot
        }
        let gapPos = into - side
        return gapPos < gap / 2 ? slot : min(count - 1, slot + 1)
    }
}

/// One address in the year grid.
struct HeatmapAddress: Equatable, Sendable {
    var column: Int
    var row: Int
}

/// The weeks the card draws, oldest column first.
struct UsageHeatmapModel: Equatable {
    struct Cell: Equatable, Identifiable {
        var date: String
        var day: UsageDay?
        var id: String { date }
    }

    var columns: [[Cell]]
    var peak: Int

    var rowCounts: [Int] { columns.map(\.count) }

    func cell(at address: HeatmapAddress) -> Cell? {
        guard columns.indices.contains(address.column) else { return nil }
        let column = columns[address.column]
        guard column.indices.contains(address.row) else { return nil }
        return column[address.row]
    }

    /// The window ending on `today`, padded back to a week boundary.
    ///
    /// `span` is the number of days, ending today. The first column is usually
    /// short of the window's start — the year did not start on the calendar's
    /// first weekday — and those leading days are drawn so every other column
    /// stays a week.
    static func make(
        days: [UsageDay],
        span: Int = 371,
        today: Date = .now,
        calendar: Calendar = .current,
    ) -> UsageHeatmapModel {
        let byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        let startOfToday = calendar.startOfDay(for: today)
        let start = calendar.date(byAdding: .day, value: -(max(span, 1) - 1), to: startOfToday) ?? startOfToday
        let weekday = calendar.component(.weekday, from: start)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        let first = calendar.date(byAdding: .day, value: -lead, to: start) ?? start
        let count = calendar.dateComponents([.day], from: first, to: startOfToday).day ?? span
        let cells: [Cell] = (0...max(0, count)).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: first) else { return nil }
            let label = iso(from: date, calendar: calendar)
            return Cell(date: label, day: byDate[label])
        }
        let columns = stride(from: 0, to: cells.count, by: 7).map { start in
            Array(cells[start..<min(start + 7, cells.count)])
        }
        let peak = max(1, cells.compactMap { $0.day?.tokens }.max() ?? 0)
        return UsageHeatmapModel(columns: columns, peak: peak)
    }

    static func iso(from date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(from isoDate: String, calendar: Calendar) -> Date? {
        let parts = isoDate.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return calendar.date(from: components)
    }

    /// A short local date, "Dec 14" or "12月14日".
    static func shortDateLabel(
        _ isoDate: String,
        calendar: Calendar = .current,
        locale: Locale = .current,
    ) -> String {
        guard let date = date(from: isoDate, calendar: calendar) else { return isoDate }
        return date.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated)
                .day(),
        )
    }
}

/// The six readings, folded from the host's rows.
struct HomeUsageFigures: Equatable {
    var sessions: String
    var messagesLabel: String
    var activeDaysLabel: String
    var tokens: String
    var busiestHour: String
    var topModel: String

    static func make(overview: UsageOverview?, loading: Bool) -> HomeUsageFigures {
        guard let overview else {
            let mark = loading ? "…" : "—"
            return HomeUsageFigures(
                sessions: mark,
                messagesLabel: mark,
                activeDaysLabel: mark,
                tokens: mark,
                busiestHour: mark,
                topModel: mark,
            )
        }
        let messages = overview.days.reduce(0) { $0 + $1.messages }
        let tokens = overview.days.reduce(0) { $0 + $1.tokens }
        return HomeUsageFigures(
            sessions: overview.sessions.formatted(),
            messagesLabel: messagesLabel(messages),
            activeDaysLabel: activeDaysLabel(overview.days.count),
            tokens: tokens.formatted(),
            busiestHour: busiestHour(in: overview),
            topModel: topModel(in: overview),
        )
    }

    static func messagesLabel(_ count: Int) -> String {
        String(format: String(localized: "%lld messages"), locale: .current, count)
    }

    static func activeDaysLabel(_ count: Int) -> String {
        String(format: String(localized: "%lld active days"), locale: .current, count)
    }

    /// The hour the history spent most of its messages in, as `HH:00`.
    static func busiestHour(in overview: UsageOverview) -> String {
        var buckets = Array(repeating: 0, count: 24)
        for day in overview.days {
            for (hour, count) in (day.hours ?? []).enumerated() where hour < 24 {
                buckets[hour] += count
            }
        }
        guard let peak = buckets.max(), peak > 0, let hour = buckets.firstIndex(of: peak) else {
            return "—"
        }
        return String(format: "%02d:00", hour)
    }

    /// The model that answered most of the history's messages.
    static func topModel(in overview: UsageOverview) -> String {
        var byModel: [String: Int] = [:]
        for day in overview.days {
            for usage in day.models ?? [] {
                byModel[usage.model, default: 0] += usage.messages
            }
        }
        return byModel.max { $0.value < $1.value }?.key ?? "—"
    }
}

/// Which agent a recent row belongs to, and the workspace name beside it.
enum HomeSessionMark {
    /// The engine named by `sessionId`'s prefix, or `fallback` when it has none.
    static func engine(sessionId: String, fallback: AgentEngine) -> AgentEngine {
        guard let colon = sessionId.firstIndex(of: ":"), colon != sessionId.startIndex else {
            return fallback
        }
        return AgentEngine(rawValue: String(sessionId[..<colon])) ?? fallback
    }

    /// The last path component of a working directory, when it names a folder.
    static func workspaceName(cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = (cwd as NSString).lastPathComponent
        guard !name.isEmpty, name != "/", name != "." else { return nil }
        return name
    }
}

// MARK: - Ink

private enum UsageHeatmapInk {
    static func step(_ step: Int) -> Color {
        let opacity = 0.22 + 0.78 * (Double(min(max(step, 0), 3)) / 3)
        return Color.accentColor.opacity(opacity)
    }

    static func fill(for day: UsageDay?, peak: Int) -> Color {
        guard let day, day.tokens > 0 || day.messages > 0 else {
            return Color.secondary.opacity(0.16)
        }
        let share = Double(day.tokens) / Double(max(peak, 1))
        let step = min(3, max(0, Int((share * 4).rounded(.up)) - 1))
        return self.step(step)
    }
}

/// A frame as tall as the year of squares, and as wide as it is offered.
private struct UsageHeatmapFrame: Layout {
    var columnCount: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = max(0, proposal.width ?? 0)
        guard width > 1 else { return CGSize(width: width, height: 1) }
        let side = UsageHeatmapGeometry.cellSide(width: width, columnCount: max(columnCount, 1))
        return CGSize(width: width, height: UsageHeatmapGeometry.gridHeight(side: side))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {}
}

private struct HeatmapWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Year card

/// The year as one card: the total, the weeks, and three figures.
struct HomeYearCard: View {
    var overview: UsageOverview?
    var loading: Bool
    var span: Int = 371

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: HeatmapAddress?

    private var figures: HomeUsageFigures {
        HomeUsageFigures.make(overview: overview, loading: loading)
    }

    private var heatmap: UsageHeatmapModel {
        UsageHeatmapModel.make(days: overview?.days ?? [], span: span)
    }

    private var selectedCell: UsageHeatmapModel.Cell? {
        selection.flatMap { heatmap.cell(at: $0) }
    }

    private var tokenText: String {
        guard let cell = selectedCell else { return figures.tokens }
        return (cell.day?.tokens ?? 0).formatted()
    }

    private var selectedDateLabel: String {
        guard let cell = selectedCell else { return " " }
        return UsageHeatmapModel.shortDateLabel(cell.date)
    }

    private var dayDetail: String {
        guard let cell = selectedCell else { return " " }
        guard let day = cell.day else { return String(localized: "No activity") }
        return HomeUsageFigures.messagesLabel(day.messages)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hero
            UsageHeatmap(model: heatmap, selection: selection, onScrub: scrub, onEnd: release)
            VStack(alignment: .leading, spacing: 12) {
                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 0.5)
                metrics
            }
        }
        .padding(18)
        .background(
            .fill.quaternary,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous),
        )
        .mizarFeedback(.selection, trigger: selectedCell?.date) { _, new in
            new != nil
        }
        .onChange(of: overview) { _, _ in
            selection = nil
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        Text("Last year")
                            .opacity(selection == nil ? 1 : 0)
                            .accessibilityHidden(selection != nil)
                        Text(selectedDateLabel)
                            .opacity(selection == nil ? 0 : 1)
                            .accessibilityHidden(selection == nil)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    if loading {
                        ProgressView()
                            .controlSize(.mini)
                            .opacity(selection == nil ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { step in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(UsageHeatmapInk.step(step))
                            .frame(width: 8, height: 8)
                    }
                }
                .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(tokenText)
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("tokens")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            ZStack(alignment: .leading) {
                HStack(spacing: 5) {
                    Text(figures.activeDaysLabel)
                        .accessibilityIdentifier("home.reading.Active days")
                    Text("·")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(figures.messagesLabel)
                        .accessibilityIdentifier("home.reading.Messages")
                }
                .opacity(selection == nil ? 1 : 0)
                .accessibilityHidden(selection != nil)
                Text(dayDetail)
                    .opacity(selection == nil ? 0 : 1)
                    .accessibilityHidden(selection == nil)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var metrics: some View {
        HStack(alignment: .top, spacing: 12) {
            metric("Sessions", value: figures.sessions, id: "Sessions")
            metric("Busiest hour", value: figures.busiestHour, id: "Busiest hour")
            metric("Top model", value: figures.topModel, id: "Top model", expands: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.readings")
    }

    private func metric(
        _ title: LocalizedStringKey,
        value: String,
        id: String,
        expands: Bool = false,
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(expands ? 0.75 : 0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(expands ? 1 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.reading.\(id)")
    }

    private func scrub(_ address: HeatmapAddress?) {
        guard let address, address != selection else { return }
        var transaction = Transaction()
        transaction.animation = reduceMotion ? .mizarFade : .easeOut(duration: 0.16)
        withTransaction(transaction) { selection = address }
    }

    private func release() {
        guard selection != nil else { return }
        withMizarAnimation(.mizarSnappy) { selection = nil }
    }
}

/// The 53 weeks, drawn in the card and scrubbed by a finger.
struct UsageHeatmap: View {
    var model: UsageHeatmapModel
    var selection: HeatmapAddress?
    var onScrub: (HeatmapAddress?) -> Void
    var onEnd: () -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        let columns = model.columns.count
        UsageHeatmapFrame(columnCount: max(columns, 1)) { EmptyView() }
            .overlay {
                GeometryReader { proxy in
                    let side = UsageHeatmapGeometry.cellSide(
                        width: proxy.size.width,
                        columnCount: max(columns, 1),
                    )
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(model.columns.enumerated()), id: \.offset) { column, cells in
                            ForEach(Array(cells.enumerated()), id: \.element.id) { row, cell in
                                square(cell, column: column, row: row, side: side)
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: HeatmapWidthKey.self, value: proxy.size.width)
                }
            }
            .onPreferenceChange(HeatmapWidthKey.self) { newWidth in
                if newWidth != width { width = newWidth }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard width > 0 else { return }
                        let hit = UsageHeatmapGeometry.cellIndex(
                            at: value.location,
                            width: width,
                            columnCount: model.columns.count,
                            rowCounts: model.rowCounts,
                        )
                        onScrub(hit.map { HeatmapAddress(column: $0.column, row: $0.row) })
                    }
                    .onEnded { _ in onEnd() },
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Work in the last year"))
            .accessibilityIdentifier("home.heatmap")
    }

    private func square(
        _ cell: UsageHeatmapModel.Cell,
        column: Int,
        row: Int,
        side: CGFloat,
    ) -> some View {
        let selected = selection?.column == column && selection?.row == row
        let radius = max(1.5, side * 0.22)
        let center = UsageHeatmapGeometry.center(column: column, row: row, side: side)
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(UsageHeatmapInk.fill(for: cell.day, peak: model.peak))
            .frame(width: side, height: side)
            .scaleEffect(selected ? 1.35 : 1)
            .opacity(selection != nil && !selected ? 0.6 : 1)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 1.5)
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.primary, lineWidth: 1)
                        }
                }
            }
            .position(x: center.x, y: center.y)
            .zIndex(selected ? 1 : 0)
    }
}

// MARK: - Recent conversations

private enum RecentLayout {
    static let cardRadius: CGFloat = 28
    static let inset: CGFloat = 6
    static let rowPadding: CGFloat = 8
    static let markColumn: CGFloat = 36
    static let markSpacing: CGFloat = 12
    static var rowRadius: CGFloat { Theme.concentric(cardRadius, inset: inset) }
    static var separatorLeading: CGFloat { rowPadding + markColumn + markSpacing }
}

/// The recent conversations, in one rounded group.
struct HomeRecentCard: View {
    var sessions: [SessionRow]
    var titles: [String: String]
    var fallbackEngine: AgentEngine
    var open: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if sessions.isEmpty {
                Text("No conversation yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)
                    .accessibilityIdentifier("home.lastSession")
            } else {
                ForEach(Array(sessions.prefix(4).enumerated()), id: \.element.sessionId) { index, session in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(height: 0.5)
                            .padding(.leading, RecentLayout.separatorLeading)
                    }
                    HomeRecentRow(
                        session: session,
                        title: title(for: session),
                        leads: index == 0,
                        engine: HomeSessionMark.engine(
                            sessionId: session.sessionId,
                            fallback: fallbackEngine,
                        ),
                        open: { open(session.sessionId) },
                    )
                }
            }
        }
        .padding(RecentLayout.inset)
        .background(
            .fill.quaternary,
            in: RoundedRectangle(cornerRadius: RecentLayout.cardRadius, style: .continuous),
        )
    }

    private func title(for session: SessionRow) -> String {
        if let named = titles[session.sessionId], !named.isEmpty { return named }
        if let named = session.title, !named.isEmpty { return named }
        if let workspace = HomeSessionMark.workspaceName(cwd: session.cwd) { return workspace }
        return session.sessionId
    }
}

private struct HomeRecentRow: View {
    let session: SessionRow
    let title: String
    let leads: Bool
    let engine: AgentEngine
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: RecentLayout.markSpacing) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(leads ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, RecentLayout.rowPadding)
            .padding(.vertical, leads ? 10 : 8)
            .contentShape(RoundedRectangle(cornerRadius: RecentLayout.rowRadius, style: .continuous))
        }
        .buttonStyle(HomeRecentRowStyle(radius: RecentLayout.rowRadius))
        .accessibilityIdentifier(leads ? "home.lastSession" : "home.recent.\(session.sessionId)")
    }

    private var mark: some View {
        Group {
            if leads {
                AgentMark(engine: engine, size: 18)
                    .frame(width: RecentLayout.markColumn, height: RecentLayout.markColumn)
                    .background(Color.primary.opacity(0.06), in: Circle())
            } else {
                AgentMark(engine: engine, size: 16)
                    .frame(width: RecentLayout.markColumn, height: RecentLayout.markColumn)
            }
        }
    }

    private var detail: String {
        let when = session.updatedDate.formatted(
            .relative(presentation: .numeric, unitsStyle: .abbreviated),
        )
        guard leads, let workspace = HomeSessionMark.workspaceName(cwd: session.cwd) else {
            return when
        }
        return "\(workspace) · \(when)"
    }
}

private struct HomeRecentRowStyle: ButtonStyle {
    var radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.06 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(
                configuration.isPressed ? .easeOut(duration: 0.08) : .mizarSnappy,
                value: configuration.isPressed,
            )
    }
}

#Preview {
    HomeYearCard(overview: nil, loading: true)
        .padding()
}
