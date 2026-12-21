//
//  NarrativeProcessView.swift
//  DSH-Mizar
//
//  One process row and the fixed-height drawer under it.
//
//  The row stays under the user bubble and above the answer for the whole
//  life of the segment: starting, live, settled, and read back later. Apple
//  Design and Classic share this row. Only the surrounding bubbles differ.
//

import SwiftUI
import MizarKit

/// How long a narrative interval reads, in the app's language.
enum NarrativeDuration {
    /// A clock phrase such as `2分14秒` or `2m 14s`.
    static func phrase(seconds: Int) -> String {
        let seconds = max(0, seconds)
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remain = seconds % 60
        if chinese {
            if hours > 0 { return "\(hours)小时\(minutes)分" }
            if minutes > 0 { return "\(minutes)分\(remain)秒" }
            return "\(remain)秒"
        }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(remain)s" }
        return "\(remain)s"
    }

    /// A short trailing clock for one long action, such as `18s` or `18秒`.
    static func compact(seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds >= 3600 {
            let hours = seconds / 3600
            return chinese ? "\(hours)小时" : "\(hours)h"
        }
        if seconds >= 60 {
            let minutes = seconds / 60
            return chinese ? "\(minutes)分" : "\(minutes)m"
        }
        return chinese ? "\(seconds)秒" : "\(seconds)s"
    }

    static func phrase(from startMs: Int64, to end: Date) -> String {
        let start = Date(timeIntervalSince1970: Double(startMs) / 1000)
        return phrase(seconds: Int(end.timeIntervalSince(start).rounded(.down)))
    }

    private static var chinese: Bool {
        Locale.current.language.languageCode?.identifier.hasPrefix("zh") == true
    }
}

/// The process segments that belong between two prompts, then their answers.
struct NarrativeSegmentColumn: View {
    let segments: [TurnNarrativeSegment]
    let answers: [String: NarrativeAnswerState]
    var offline = false
    var onTapDelegation: ((DelegationTarget) -> Void)? = nil
    /// Pinned clock for a snapshot. Nil reads the system clock.
    var now: Date? = nil
    var startsExpanded: Bool = false
    var initialExpandedGroups: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(segments) { segment in
                let answer = answers[segment.segmentId]
                let text = answer?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                NarrativeProcessView(
                    segment: segment,
                    answerStreaming: !text.isEmpty && answer?.final == false,
                    offline: offline && segment.isLive,
                    onTapDelegation: onTapDelegation,
                    now: now,
                    startsExpanded: startsExpanded,
                    initialExpandedGroups: initialExpandedGroups,
                )
                // Empty while the segment is only working. A monologue must
                // not be painted as the answer before this text exists.
                if !text.isEmpty, let answer {
                    StreamingAnswerView(text: answer.text, streaming: !answer.final && segment.isLive)
                }
            }
        }
    }
}

/// One segment: the headline, and the drawer when it is open.
struct NarrativeProcessView: View {
    let segment: TurnNarrativeSegment
    /// Whether this segment's formal answer has started to arrive.
    var answerStreaming = false
    /// Whether the link is down while this segment is still live.
    var offline = false
    var onTapDelegation: ((DelegationTarget) -> Void)? = nil
    /// Pinned clock for a snapshot. Nil reads the system clock.
    var now: Date? = nil
    var startsExpanded: Bool = false
    var initialExpandedGroups: Set<String> = []
    /// Production scrolls. A snapshot passes false because `ImageRenderer`
    /// cannot draw a `ScrollView`, and the rows are the part worth pinning.
    var scrolls = true
    /// Caps the scrolling drawer. Production stays at 240pt.
    var drawerMaxHeight: CGFloat = 240

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @DrawersStill private var drawersStill
    @State private var expanded: Bool
    @State private var browsingHistory = false
    @State private var openGroups: Set<String>

    private static let bottomID = "narrative.drawer.bottom"

    init(
        segment: TurnNarrativeSegment,
        answerStreaming: Bool = false,
        offline: Bool = false,
        onTapDelegation: ((DelegationTarget) -> Void)? = nil,
        now: Date? = nil,
        startsExpanded: Bool = false,
        initialExpandedGroups: Set<String> = [],
        scrolls: Bool = true,
        drawerMaxHeight: CGFloat = 240,
    ) {
        self.segment = segment
        self.answerStreaming = answerStreaming
        self.offline = offline
        self.onTapDelegation = onTapDelegation
        self.now = now
        self.startsExpanded = startsExpanded
        self.initialExpandedGroups = initialExpandedGroups
        self.scrolls = scrolls
        self.drawerMaxHeight = drawerMaxHeight
        _expanded = State(initialValue: startsExpanded)
        _openGroups = State(initialValue: initialExpandedGroups)
    }

    var body: some View {
        if showsRow {
            VStack(alignment: .leading, spacing: 6) {
                header
                if offline {
                    Text("The connection dropped. This process stays until it returns.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("narrative.offline")
                }
                if expanded, canExpand {
                    drawer
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(Motion.pick(.mizarSnappy), value: expanded)
            .onChange(of: answerStreaming) { _, streaming in
                guard streaming, expanded, !browsingHistory else { return }
                withMizarAnimation(.mizarSnappy) { expanded = false }
            }
        }
    }

    private var showsRow: Bool {
        !headline.isEmpty || canExpand || offline
    }

    private var canExpand: Bool {
        !segment.items.isEmpty || segment.thinking != nil
    }

    /// The sentence on the row. Live text is the focus. Settled text is the summary.
    private var headline: String {
        let raw = segment.isLive ? segment.focus : (segment.summary ?? segment.focus)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if segment.phase == .starting {
            return String(localized: "Understanding your request…")
        }
        return ""
    }

    /// A pinned `now` holds the clock. A live row otherwise ticks once a second.
    private var clockTicks: Bool {
        now == nil && segment.isLive && drawersStill && scenePhase == .active
    }

    @ViewBuilder private var header: some View {
        if canExpand {
            Button {
                withMizarAnimation(.mizarSnappy) { expanded.toggle() }
            } label: {
                headerLabel
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded
                ? String(localized: "Hide the process")
                : String(localized: "Show the process"))
            .accessibilityIdentifier("narrative.\(segment.segmentId)")
        } else {
            headerLabel
                .accessibilityIdentifier("narrative.\(segment.segmentId)")
        }
    }

    private var headerLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            headlineText
                .frame(maxWidth: .infinity, alignment: .leading)
            clock
            if canExpand {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var headlineText: some View {
        Text(headline)
            .font(.subheadline)
            .foregroundStyle(segment.isLive ? Color.primary.opacity(0.88) : Color.secondary)
            .lineLimit(1)
            .shimmering(active: segment.isLive && now == nil)
    }

    @ViewBuilder private var clock: some View {
        if clockTicks {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                clockText(at: context.date)
            }
        } else {
            clockText(at: now ?? Date())
        }
    }

    @ViewBuilder private func clockText(at now: Date) -> some View {
        if let phrase = elapsedPhrase(at: now) {
            Text(phrase)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .accessibilityLabel(phrase)
        }
    }

    private func elapsedPhrase(at now: Date) -> String? {
        guard segment.startedAt > 0 else { return nil }
        let end: Date
        if segment.isLive {
            end = now
        } else if let endedAt = segment.endedAt {
            end = Date(timeIntervalSince1970: Double(endedAt) / 1000)
        } else {
            return nil
        }
        let phrase = NarrativeDuration.phrase(from: segment.startedAt, to: end)
        return "· \(phrase)"
    }

    @ViewBuilder private var drawer: some View {
        let flow = NarrativeFlow.partition(segment.items)
        if scrolls {
            scrollingDrawer(flow)
        } else {
            // ImageRenderer proposes the whole snapshot frame. The clear rail
            // would otherwise take that height and shove the answer downward.
            drawerRows(flow)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scrollingDrawer(_ flow: NarrativeFlowPartition) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                drawerRows(flow)
                    .id(Self.bottomID)
            }
            .frame(maxHeight: drawerMaxHeight)
            .mask { feather }
            .onScrollGeometryChange(for: Bool.self) { geo in
                let overflow = geo.contentSize.height - geo.contentOffset.y - geo.containerSize.height
                return overflow > 28
            } action: { _, away in
                browsingHistory = away
            }
            .onChange(of: flow.all.map(\.id)) { _, _ in
                guard !browsingHistory else { return }
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }

    private func drawerRows(_ flow: NarrativeFlowPartition) -> some View {
        // A pinned clock is a still picture: the rail stays, the sweep does not.
        let phaseActive = now == nil && !flow.activeCluster.isEmpty && !reduceMotion && drawersStill
        return HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: ConversationAppleMetrics.processRail)
            VStack(alignment: .leading, spacing: 8) {
                if phaseActive {
                    TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
                        let cycle = timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 2.4) / 2.4
                        actionList(flow, phase: CGFloat(cycle))
                    }
                } else {
                    actionList(flow, phase: 0)
                }
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.14))
                .frame(width: ConversationAppleMetrics.processRail)
        }
        .overlay(alignment: .bottomLeading) {
            if !flow.activeCluster.isEmpty {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Theme.accentText.opacity(0.05),
                                Theme.accentText.opacity(0.9),
                                Theme.accentText.opacity(0.2),
                            ],
                            startPoint: .top,
                            endPoint: .bottom,
                        )
                    )
                    .frame(
                        width: ConversationAppleMetrics.processRail,
                        height: CGFloat(flow.activeCluster.count) * 30 + 10,
                    )
                    .padding(.bottom, segment.thinking == nil ? 4 : 26)
                    .animation(Motion.pick(.mizarSmooth), value: flow.activeCluster.count)
            }
        }
    }

    private func actionList(_ flow: NarrativeFlowPartition, phase: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(flow.all) { action in
                NarrativeActionRow(
                    action: action,
                    now: now,
                    shimmerPhase: action.status == .running ? phase : nil,
                    expanded: openGroups.contains(action.id),
                    onToggleGroup: {
                        withMizarAnimation(.mizarSnappy) {
                            if openGroups.contains(action.id) {
                                openGroups.remove(action.id)
                            } else {
                                openGroups.insert(action.id)
                            }
                        }
                    },
                    onTapDelegation: onTapDelegation,
                )
            }
            if let thinking = segment.thinking {
                NarrativeThinkingRow(thinking: thinking)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.pick(.mizarSnappy), value: flow.all.map(\.id))
    }

    private var feather: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
        }
    }
}

/// One micro-action, a group, or a remote hop.
private struct NarrativeActionRow: View {
    let action: NarrativeAction
    /// Pinned clock for a snapshot. Nil reads the system clock while a row runs.
    var now: Date? = nil
    /// Shared drawer phase while this row is still running. `nil` once it settles.
    var shimmerPhase: CGFloat?
    var expanded = false
    var nested = false
    var onToggleGroup: () -> Void = {}
    var onTapDelegation: ((DelegationTarget) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if action.kind == .group {
                Button(action: onToggleGroup) {
                    label
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded
                    ? String(localized: "Hide grouped actions")
                    : String(localized: "Show grouped actions"))
                if expanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(action.children) { child in
                            NarrativeActionRow(
                                action: child,
                                now: now,
                                shimmerPhase: child.status == .running ? shimmerPhase : nil,
                                nested: true,
                                onTapDelegation: onTapDelegation,
                            )
                        }
                    }
                    .padding(.leading, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } else if let target = action.delegation {
                Button {
                    onTapDelegation?(target)
                } label: {
                    label
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Open the delegated session"))
                .accessibilityIdentifier("narrative.delegation.\(action.id)")
            } else {
                label
                    .accessibilityElement(children: .combine)
            }
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            NarrativeActionGlyph(action: action)
            fact
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsClock, let started = action.startedAt {
                Text(NarrativeDuration.compact(seconds: elapsed(from: started)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if action.kind == .group {
                Text("\(action.children.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            if action.delegation != nil {
                Text("↗")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.accentText)
                if action.delegation?.archived == true {
                    Text(String(localized: "Archived"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.leading, nested ? 0 : 0)
    }

    private var fact: some View {
        NarrativeFactText(
            text: action.isSettled ? action.pastText : action.presentText,
            caution: action.status == .failed || action.status == .rejected,
            phase: shimmerPhase,
        )
        .font(.subheadline)
        .lineLimit(2)
    }

    private var showsClock: Bool {
        guard action.longRunning else { return false }
        if action.status == .running { return true }
        return action.endedAt != nil && action.startedAt != nil
    }

    private func elapsed(from startMs: Int64) -> Int {
        let endMs: Int64
        if let endedAt = action.endedAt {
            endMs = endedAt
        } else if let now {
            endMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        } else {
            endMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
        return max(0, Int((endMs - startMs) / 1000))
    }
}

/// The file or tool mark at the start of a micro-action.
private struct NarrativeActionGlyph: View {
    let action: NarrativeAction

    var body: some View {
        Image(systemName: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .frame(width: 16, alignment: .center)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch action.kind {
        case .group: "square.stack.3d.up"
        case .remote: "desktopcomputer"
        case .subagent: "person.2"
        case .browser: "safari"
        case .search: "magnifyingglass"
        case .command: "terminal"
        case .read: fileSymbol
        case .write, .edit: "square.and.pencil"
        case .tool: fileSymbol
        }
    }

    private var fileSymbol: String {
        switch action.fileExt?.lowercased() {
        case "swift": "swift"
        case "rs": "gearshape"
        case "ts", "tsx": "t.square"
        case "js", "jsx", "mjs": "j.square"
        case "json": "curlybraces"
        case "md", "markdown": "text.alignleft"
        case "sh", "zsh", "bash": "terminal"
        default:
            action.kind == .read ? "doc.text" : "wrench.and.screwdriver"
        }
    }

    private var color: Color {
        if action.status == .failed || action.status == .rejected {
            return Theme.waiting
        }
        switch action.fileExt?.lowercased() {
        case "swift": return Color.orange.opacity(0.85)
        case "rs": return Color(red: 0.72, green: 0.42, blue: 0.28)
        case "ts", "tsx": return Color(red: 0.28, green: 0.48, blue: 0.78)
        case "js", "jsx", "mjs": return Color(red: 0.72, green: 0.62, blue: 0.22)
        case "json": return Color.secondary
        case "md", "markdown": return Theme.accentText
        case "sh", "zsh", "bash": return Color(red: 0.28, green: 0.55, blue: 0.38)
        default: break
        }
        switch action.kind {
        case .browser, .remote, .subagent: return Theme.accentText
        case .search: return Color.secondary
        default: return Color.secondary
        }
    }
}

/// One action's sentence, with diff counts tinted and a shared shimmer while it runs.
private struct NarrativeFactText: View {
    let text: String
    var caution = false
    var phase: CGFloat?

    @Environment(\.colorScheme) private var colorScheme

    /// Compiled once. A 20Hz shimmer must not rebuild this, and a file name
    /// such as `report-123` must not be tinted as a diff.
    private static let diffRegex = try? NSRegularExpression(pattern: "(?<=\\s|^)[+-]\\d+")

    var body: some View {
        let base = caution ? Theme.waiting : Color.primary.opacity(phase == nil ? 0.62 : 0.88)
        shimmered(colored(text, base: base))
    }

    private func colored(_ raw: String, base: Color) -> Text {
        guard let expression = Self.diffRegex else {
            return Text(raw).foregroundColor(base)
        }
        let ns = raw as NSString
        let matches = expression.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return Text(raw).foregroundColor(base)
        }
        var pieces: [Text] = []
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let prefix = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                pieces.append(Text(prefix).foregroundColor(base))
            }
            let token = ns.substring(with: match.range)
            let tint = token.hasPrefix("+")
                ? Color(red: 0.22, green: 0.55, blue: 0.34)
                : Color(red: 0.70, green: 0.34, blue: 0.30)
            pieces.append(Text(token).foregroundColor(tint).monospacedDigit())
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            pieces.append(Text(ns.substring(from: cursor)).foregroundColor(base))
        }
        return pieces.reduce(Text(verbatim: "")) { partial, next in
            Text("\(partial)\(next)")
        }
    }

    /// Light mode keeps a thin accent sheen so dark type stays readable.
    /// Dark mode uses a soft white-blue starlight band.
    private var shimmerColors: [Color] {
        if colorScheme == .dark {
            return [
                .clear,
                Color(red: 0.76, green: 0.86, blue: 1.0).opacity(0.22),
                Color(red: 0.95, green: 0.97, blue: 1.0).opacity(0.82),
                Color(red: 0.76, green: 0.86, blue: 1.0).opacity(0.22),
                .clear,
            ]
        }
        return [
            .clear,
            Theme.accentText.opacity(0.04),
            Theme.accentText.opacity(0.38),
            Color.white.opacity(0.20),
            Theme.accentText.opacity(0.38),
            .clear,
        ]
    }

    @ViewBuilder private func shimmered(_ content: Text) -> some View {
        if let phase {
            content.overlay {
                GeometryReader { geo in
                    let width = geo.size.width
                    LinearGradient(
                        colors: shimmerColors,
                        startPoint: .leading,
                        endPoint: .trailing,
                    )
                    .frame(width: max(28, width * 0.42))
                    .offset(x: -width * 0.45 + phase * width * 1.5)
                }
                .mask(content)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}

/// The quiet thinking line at the bottom of the drawer.
private struct NarrativeThinkingRow: View {
    let thinking: NarrativeThinking

    var body: some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .accessibilityIdentifier("narrative.thinking")
    }

    private var label: String {
        if thinking.active {
            return String(localized: "Thinking it through")
        }
        if let elapsed = thinking.elapsedMs {
            let phrase = NarrativeDuration.phrase(seconds: max(1, Int(elapsed / 1000)))
            return String(format: String(localized: "Thought for %@"), phrase)
        }
        return String(localized: "Thought for a moment")
    }
}
