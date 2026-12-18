//
//  HomeInsightsCards.swift
//  DSH-Mizar
//
//  The home page's supporting cards: what is running now, the two small
//  readings under the year card, and the liquid-glass way into a new session.
//
//  Every figure is folded from the host's own `UsageOverview` and the session
//  list; nothing here invents data. The derived work is lazy and cached so a
//  finger scrubbing the heatmap never recomputes a year of history.
//

import SwiftUI
import MizarKit

// MARK: - Metrics & surface

enum HomeMetrics {
    static let cardRadius: CGFloat = 28
    static let cardPadding: CGFloat = 18
    static let cardInset: CGFloat = 6
    static let rowRadius: CGFloat = Theme.concentric(28, inset: 6)
    static let fabHeight: CGFloat = 48
}

/// The shared card surface: grouped paper, a hairline edge highlight and a
/// whisper of light-mode shadow.
struct HomeCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: HomeMetrics.cardRadius, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: HomeMetrics.cardRadius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
                        lineWidth: 0.5,
                    )
            }
            .shadow(
                color: colorScheme == .dark ? .clear : Color.black.opacity(0.035),
                radius: 12,
                y: 4,
            )
    }
}

extension View {
    func homeCardSurface() -> some View {
        modifier(HomeCardSurface())
    }
}

// MARK: - Insights data

struct HomeModelShare: Equatable, Identifiable, Sendable {
    var name: String
    var displayName: String
    var messages: Int
    var share: Double

    var id: String { name }
}

/// The folded readings behind the bento cards, all pure values.
struct HomeInsightsData: Equatable, Sendable {
    var hourlyBuckets: [Int]
    var peakHour: Int?
    var topModels: [HomeModelShare]
    var inputTokens: Int
    var outputTokens: Int
    var currentStreakDays: Int

    static let empty = HomeInsightsData(
        hourlyBuckets: Array(repeating: 0, count: 24),
        peakHour: nil,
        topModels: [],
        inputTokens: 0,
        outputTokens: 0,
        currentStreakDays: 0,
    )

    static func make(
        overview: UsageOverview?,
        today: Date = .now,
        calendar: Calendar = .current,
    ) -> HomeInsightsData {
        guard let overview, !overview.days.isEmpty else { return .empty }

        var buckets = Array(repeating: 0, count: 24)
        var byModel: [String: Int] = [:]
        var inputTokens = 0
        var outputTokens = 0

        for day in overview.days {
            inputTokens += day.inputTokens
            outputTokens += day.outputTokens
            for (hour, count) in (day.hours ?? []).enumerated() where hour < 24 {
                buckets[hour] += count
            }
            for usage in day.models ?? [] {
                byModel[usage.model, default: 0] += usage.messages
            }
        }

        let peak = buckets.max() ?? 0
        let peakHour = peak > 0 ? buckets.firstIndex(of: peak) : nil

        let totalModelMessages = byModel.values.reduce(0, +)
        let topModels: [HomeModelShare] = byModel
            .sorted { left, right in
                if left.value != right.value { return left.value > right.value }
                return left.key < right.key
            }
            .prefix(3)
            .map { name, messages in
                HomeModelShare(
                    name: name,
                    displayName: shortModelName(name),
                    messages: messages,
                    share: Double(messages) / Double(max(totalModelMessages, 1)),
                )
            }

        return HomeInsightsData(
            hourlyBuckets: buckets,
            peakHour: peakHour,
            topModels: Array(topModels),
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            currentStreakDays: streakDays(in: overview, today: today, calendar: calendar),
        )
    }

    /// Consecutive active days ending today, or yesterday when today has not
    /// been touched yet.
    private static func streakDays(
        in overview: UsageOverview,
        today: Date,
        calendar: Calendar,
    ) -> Int {
        let active: Set<String> = Set(overview.days.compactMap { day in
            let hasActivity = day.messages > 0
                || day.tokens > 0
                || (day.hours ?? []).contains { $0 > 0 }
            return hasActivity ? day.date : nil
        })
        guard !active.isEmpty else { return 0 }
        let startOfToday = calendar.startOfDay(for: today)
        func contains(_ offset: Int) -> Bool {
            guard let date = calendar.date(byAdding: .day, value: offset, to: startOfToday) else {
                return false
            }
            return active.contains(UsageHeatmapModel.iso(from: date, calendar: calendar))
        }
        var cursor: Int
        if contains(0) {
            cursor = 0
        } else if contains(-1) {
            cursor = -1
        } else {
            return 0
        }
        var count = 0
        while contains(cursor) {
            count += 1
            cursor -= 1
        }
        return count
    }

    static func compactTokens(_ count: Int) -> String {
        let value = max(count, 0)
        if value < 1_000 { return "\(value)" }
        func trimmed(_ scaled: Double, _ suffix: String) -> String {
            let rounded = (scaled * 10).rounded() / 10
            if rounded == rounded.rounded() {
                return "\(Int(rounded))\(suffix)"
            }
            return String(format: "%.1f%@", rounded, suffix)
        }
        if value < 1_000_000 {
            return trimmed(Double(value) / 1_000, "K")
        }
        return trimmed(Double(value) / 1_000_000, "M")
    }

    static func shortModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        if let slash = trimmed.lastIndex(of: "/") {
            let tail = trimmed[trimmed.index(after: slash)...]
            if !tail.isEmpty { return String(tail) }
        }
        return trimmed
    }
}

// MARK: - Running sessions

struct HomeRunningCard: View {
    var sessions: [SessionRow]
    var titles: [String: String]
    var fallbackEngine: AgentEngine
    var open: (String) -> Void

    private var visible: [SessionRow] {
        Array(sessions.filter { $0.running && !$0.isSubagent }.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            VStack(spacing: 2) {
                ForEach(visible, id: \.sessionId) { session in
                    row(session)
                }
            }
        }
        .padding(HomeMetrics.cardInset)
        .homeCardSurface()
        .accessibilityIdentifier("home.running.card")
    }

    private var header: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Theme.running.opacity(0.20))
                    .frame(width: 12, height: 12)
                Circle()
                    .fill(Theme.running)
                    .frame(width: 6, height: 6)
            }
            .accessibilityHidden(true)
            Text("Running")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.running)
            Spacer(minLength: 8)
            Text("\(visible.count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func row(_ session: SessionRow) -> some View {
        let engine = HomeSessionMark.engine(sessionId: session.sessionId, fallback: fallbackEngine)
        return Button {
            open(session.sessionId)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Theme.running.opacity(0.12))
                        .frame(width: 36, height: 36)
                    AgentMark(engine: engine, size: 17)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: session))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(detail(for: session))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: HomeMetrics.rowRadius, style: .continuous))
        }
        .buttonStyle(HomeRecentRowStyle(radius: HomeMetrics.rowRadius))
        .accessibilityIdentifier("home.running.\(session.sessionId)")
    }

    private func title(for session: SessionRow) -> String {
        if let named = titles[session.sessionId], !named.isEmpty { return named }
        if let named = session.title, !named.isEmpty { return named }
        if let workspace = HomeSessionMark.workspaceName(cwd: session.cwd) { return workspace }
        return session.sessionId
    }

    private func detail(for session: SessionRow) -> String {
        let started = session.turnStartedAt
            .map { Date(timeIntervalSince1970: $0 / 1_000) }
            ?? session.updatedDate
        let when = started.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
        guard let workspace = HomeSessionMark.workspaceName(cwd: session.cwd) else { return when }
        return "\(workspace) · \(when)"
    }
}

// MARK: - Bento readings

struct HomeInsightsBento: View {
    var overview: UsageOverview?
    var loading: Bool
    var figures: HomeUsageFigures
    var insights: HomeInsightsData

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) {
                    rhythm
                    models
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    rhythm
                    models
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.readings")
    }

    private var rhythm: some View {
        HomeRhythmBentoCard(figures: figures, insights: insights)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var models: some View {
        HomeModelsBentoCard(overview: overview, loading: loading, figures: figures, insights: insights)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct HomeRhythmBentoCard: View {
    let figures: HomeUsageFigures
    let insights: HomeInsightsData

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "clock.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Daily rhythm")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(figures.busiestHour)
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(minHeight: 28, alignment: .bottomLeading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home.reading.Busiest hour")
                Text("Peak hour")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            HomeHourlyRhythmChart(buckets: insights.hourlyBuckets, peakHour: insights.peakHour)
                .equatable()
                .frame(height: 42)
            HStack {
                Text("00")
                Spacer(minLength: 0)
                Text("12")
                Spacer(minLength: 0)
                Text("24")
            }
            .font(.system(size: 9, weight: .regular).monospacedDigit())
            .foregroundStyle(.tertiary)
            Spacer(minLength: 2)
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(height: 0.5)
            HStack(spacing: 4) {
                Text("Sessions")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(figures.sessions)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("home.reading.Sessions")
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .homeCardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.bento.rhythm")
    }
}

private struct HomeHourlyRhythmChart: View, Equatable {
    let buckets: [Int]
    let peakHour: Int?

    nonisolated static func == (lhs: HomeHourlyRhythmChart, rhs: HomeHourlyRhythmChart) -> Bool {
        lhs.buckets == rhs.buckets && lhs.peakHour == rhs.peakHour
    }

    var body: some View {
        Canvas { context, size in
            let count = 24
            let peak = max(buckets.max() ?? 0, 1)
            let slot = size.width / CGFloat(count)
            let barWidth = max(1.5, slot * 0.62)
            let corner = min(barWidth / 2, 2.0)
            for hour in 0..<count {
                let value = hour < buckets.count ? buckets[hour] : 0
                let ratio = Double(value) / Double(peak)
                let height = value > 0 ? max(3, CGFloat(ratio) * size.height) : 3
                let rect = CGRect(
                    x: CGFloat(hour) * slot + (slot - barWidth) / 2,
                    y: size.height - height,
                    width: barWidth,
                    height: height,
                )
                let color: Color
                if value <= 0 {
                    color = Color.secondary.opacity(0.14)
                } else if peakHour == hour {
                    color = Color.accentColor
                } else {
                    color = Color.accentColor.opacity(0.32)
                }
                let path = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
                context.fill(path, with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct HomeModelsBentoCard: View {
    let overview: UsageOverview?
    let loading: Bool
    let figures: HomeUsageFigures
    let insights: HomeInsightsData

    private var topModelTitle: String {
        let raw = figures.topModel
        if raw == "—" || raw == "…" { return raw }
        return HomeInsightsData.shortModelName(raw)
    }

    private var activeDaysText: String {
        guard let overview else { return loading ? "…" : "—" }
        let count = overview.days.filter {
            $0.messages > 0 || $0.tokens > 0 || ($0.hours ?? []).contains { $0 > 0 }
        }.count
        return count.formatted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Top models")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(topModelTitle)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(minHeight: 28, alignment: .bottomLeading)
                    .accessibilityIdentifier("home.reading.Top model")
                Text("Most used")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            modelShares
                .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
            Spacer(minLength: 2)
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(height: 0.5)
            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .homeCardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.bento.models")
    }

    private var modelShares: some View {
        VStack(alignment: .leading, spacing: 7) {
            if insights.topModels.isEmpty {
                ForEach(Array([0.72, 0.5, 0.32].enumerated()), id: \.offset) { _, fraction in
                    VStack(alignment: .leading, spacing: 3) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.secondary.opacity(0.12))
                            .frame(width: 58, height: 7)
                        HomeShareBarCanvas(fraction: fraction, fill: Color.secondary.opacity(0.16))
                            .equatable()
                            .frame(height: 5)
                    }
                }
            } else {
                ForEach(Array(insights.topModels.prefix(3).enumerated()), id: \.element.id) { index, share in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(share.displayName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(percentText(share.share))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        HomeShareBarCanvas(fraction: share.share, fill: barColor(index))
                            .equatable()
                            .frame(height: 5)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var footer: some View {
        if insights.currentStreakDays > 0 {
            HStack(spacing: 4) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.waiting)
                Text(String(format: String(localized: "%lldd streak"), locale: .current, insights.currentStreakDays))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        } else {
            HStack(spacing: 4) {
                Text("Active days")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(activeDaysText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private func percentText(_ share: Double) -> String {
        let value = clamped(share) * 100
        if value > 0, value < 1 { return "<1%" }
        return "\(Int(value.rounded()))%"
    }

    private func clamped(_ share: Double) -> CGFloat {
        CGFloat(min(max(share, 0), 1))
    }

    private func barColor(_ index: Int) -> Color {
        switch index {
        case 0: Color.accentColor
        case 1: Color.accentColor.opacity(0.55)
        default: Color.accentColor.opacity(0.28)
        }
    }
}

/// Single-pass capsule share bar without per-row `GeometryReader` layout cost.
private struct HomeShareBarCanvas: View, Equatable {
    let fraction: Double
    let fill: Color

    nonisolated static func == (lhs: HomeShareBarCanvas, rhs: HomeShareBarCanvas) -> Bool {
        lhs.fraction == rhs.fraction && lhs.fill == rhs.fill
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let clamped = CGFloat(min(max(fraction, 0), 1))
            let radius = size.height / 2
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
            context.fill(track, with: .color(Color.secondary.opacity(0.14)))
            let fillWidth = max(size.height, size.width * clamped)
            let bar = Path(
                roundedRect: CGRect(x: 0, y: 0, width: min(size.width, fillWidth), height: size.height),
                cornerRadius: radius,
            )
            context.fill(bar, with: .color(fill))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - New session morph overlay

struct HomeNewSessionMorphOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(ShellState.self) private var shell: ShellState?
    @Environment(\.scenePhase) private var scenePhase

    @State private var expanded = false
    @Namespace private var glass

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = min(300, max(220, proxy.size.width - 32))
            let cardMaxHeight = min(360, max(180, proxy.size.height - 40))
            ZStack(alignment: .bottomTrailing) {
                GlassEffectContainer(spacing: 0) {
                    if expanded {
                        card(width: cardWidth, maxHeight: cardMaxHeight)
                            .padding(.trailing, 16)
                            .padding(.bottom, 14)
                    } else {
                        capsuleButton
                            .padding(.trailing, 18)
                            .padding(.bottom, 14)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomTrailing)
        }
        .mizarFeedback(.impact(flexibility: .soft), trigger: expanded)
        .onChange(of: shell?.isDragging) { _, dragging in
            if dragging == true { collapse() }
        }
        .onChange(of: shell?.settledOpen) { _, open in
            if open == true { collapse() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { collapse() }
        }
    }

    private var capsuleButton: some View {
        Button {
            withMizarAnimation(.mizarMorphIn) { expanded = true }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                Text("New session")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 18)
            .frame(height: HomeMetrics.fabHeight)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("home.newSession", in: glass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier("home.newSession")
    }

    private func card(width: CGFloat, maxHeight: CGFloat) -> some View {
        SidebarCreateCard(maxCardHeight: maxHeight) { collapse() }
            .frame(width: width)
            .frame(maxHeight: maxHeight, alignment: .bottom)
            .clipShape(RoundedRectangle(cornerRadius: HomeMetrics.cardRadius, style: .continuous))
            .glassEffect(
                .regular,
                in: .rect(cornerRadius: HomeMetrics.cardRadius, style: .continuous),
            )
            .glassEffectID("home.newSession", in: glass)
            .glassEffectTransition(.matchedGeometry)
            .background {
                OutsideWindowTouchObserver(isActive: expanded) { collapse() }
            }
            .accessibilityElement(children: .contain)
    }

    private func collapse() {
        guard expanded else { return }
        withMizarAnimation(.mizarMorphOut) {
            expanded = false
        }
    }
}
