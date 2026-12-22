//
//  SessionSubagentsCard.swift
//  DSH-Mizar
//
//  The subagent census that used to live on the drawer's middle page.
//  Native children come from the session list. Remote hops come from the
//  narrative. A child that is both is one row, and only a remote hop opens.
//

import SwiftUI
import MizarKit

/// One delegated child, as this card can state it.
struct SubagentSnapshot: Equatable {
    var status: SubagentStatus?
    var spent: TimeInterval?
    var runningSince: Date?
    var tokens: Int?
    var name: String?

    init(row: SessionRow, cached: CachedConversation?, frame: SessionStatsFrame?) {
        let turns = settlingStaleRuns(in: cached?.turns ?? [])
        let open = turns.last { $0.isRunning }

        if row.running || open != nil {
            status = .running
            runningSince = open?.beganAt
        } else if let last = turns.last(where: { $0.turn != nil }) {
            status = last.failed ? .interrupted : .done
        } else {
            status = cached == nil ? nil : .done
        }

        let finished = turns.filter { !$0.isRunning }
        spent = finished.compactMap { $0.spent(asOf: Date()) }.reduce(0, +)
        tokens = frame?.tokenUsage.map { $0.billedInputTokens + $0.outputTokens }
        name = Self.name(from: frame, turns: turns)
    }

    private static func name(from frame: SessionStatsFrame?, turns: [ConversationTurn]) -> String? {
        if let title = frame?.title, !title.isEmpty { return localizeKnownHostTitle(title) }
        for turn in turns {
            if let line = turn.promptLine { return line }
        }
        return nil
    }

    /// DSH names delegated children "Background subagent <name>" on the host.
    /// Those titles are data, not UI copy. Keep the child's own suffix.
    static func localizeKnownHostTitle(_ raw: String) -> String {
        let prefixes = ["background subagent", "background sub-agent"]
        let lower = raw.lowercased()
        guard let prefix = prefixes.first(where: { lower.hasPrefix($0) }) else { return raw }
        let suffix = raw.dropFirst(prefix.count)
        return String(localized: "Background subagent") + suffix
    }
}

/// The three states a child can be in.
enum SubagentStatus: Equatable {
    case running
    case done
    case interrupted

    var label: Text {
        switch self {
        case .running: Text("Running")
        case .done: Text("Done")
        case .interrupted: Text("Interrupted")
        }
    }

    var tint: Color {
        switch self {
        case .running: Theme.accentText
        case .done: Theme.running
        case .interrupted: Theme.waiting
        }
    }
}

enum SubagentFormat {
    /// "940", "12.4k", "3.08M".
    static func tokens(_ count: Int) -> String {
        if count < 1000 { return String(count) }
        if count < 1_000_000 { return String(format: "%.1fk", Double(count) / 1000) }
        return String(format: "%.2fM", Double(count) / 1_000_000)
    }
}

/// One row in the subagent card: a native child, a remote hop, or both.
struct SessionSubagentEntry: Identifiable, Equatable {
    var id: String
    var name: String
    var status: SubagentStatus?
    var tokens: Int?
    var spent: TimeInterval?
    var runningSince: Date?
    var delegationTarget: DelegationTarget?

    /// A remote hop has a session to open. A native child with no portal does not.
    var isClickable: Bool { delegationTarget != nil }

    /// Native rows first, in the host's order. A remote hop whose session is
    /// already a native child is merged onto that row instead of listed twice.
    static func entries(
        nativeRows: [SessionRow],
        narrative: NarrativeState,
        snapshots: [String: SubagentSnapshot],
    ) -> [SessionSubagentEntry] {
        var byID: [String: SessionSubagentEntry] = [:]
        var order: [String] = []
        for (offset, row) in nativeRows.enumerated() {
            let snapshot = snapshots[row.sessionId]
            byID[row.sessionId] = SessionSubagentEntry(
                id: row.sessionId,
                name: nativeName(row: row, snapshot: snapshot, number: offset + 1),
                status: snapshot?.status ?? (row.running ? .running : nil),
                tokens: snapshot?.tokens,
                spent: snapshot?.spent,
                runningSince: snapshot?.runningSince,
                delegationTarget: nil,
            )
            order.append(row.sessionId)
        }
        for action in narrative.orderedSegments.flatMap({ flatten($0.items) }) {
            guard let target = action.delegation else { continue }
            let key = target.targetSessionId.isEmpty ? "delegation.\(target.delegationId)" : target.targetSessionId
            if var existing = byID[key] {
                if existing.delegationTarget == nil {
                    existing.delegationTarget = target
                    byID[key] = existing
                }
                continue
            }
            byID[key] = SessionSubagentEntry(
                id: key,
                name: remoteName(action: action, target: target),
                status: remoteStatus(action.status),
                tokens: nil,
                spent: nil,
                runningSince: action.status == .running ? date(ms: action.startedAt) : nil,
                delegationTarget: target,
            )
            order.append(key)
        }
        return order.compactMap { byID[$0] }
    }

    private static func flatten(_ actions: [NarrativeAction]) -> [NarrativeAction] {
        actions.flatMap { [$0] + flatten($0.children) }
    }

    private static func nativeName(row: SessionRow, snapshot: SubagentSnapshot?, number: Int) -> String {
        if let name = snapshot?.name, !name.isEmpty { return name }
        if let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return SubagentSnapshot.localizeKnownHostTitle(title)
        }
        return String(format: String(localized: "Subagent %lld", table: SidePlaneTable.name), number)
    }

    private static func remoteName(action: NarrativeAction, target: DelegationTarget) -> String {
        let host = target.targetHostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let engine = RemoteDelegationPortal.engineTitle(target.targetEngine)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty, !engine.isEmpty {
            return "\(host) · \(engine)"
        }
        let summary = (action.isSettled ? action.pastText : action.presentText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { return summary }
        if !host.isEmpty { return host }
        if !engine.isEmpty { return engine }
        return target.targetSessionId
    }

    private static func remoteStatus(_ status: NarrativeActionStatus) -> SubagentStatus {
        switch status {
        case .running: .running
        case .done: .done
        case .failed, .rejected, .interrupted: .interrupted
        }
    }

    private static func date(ms: Int64?) -> Date? {
        guard let ms else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }
}

/// Native children and remote hops, in one card.
struct SessionSubagentsCard: View {
    let sessionId: String
    var narrative = NarrativeState(sessionId: "")
    var onOpenDelegation: (DelegationTarget) -> Void = { _ in }
    var onCollapse: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @State private var snapshots: [String: SubagentSnapshot] = [:]
    @State private var pagesRequested: Set<String> = []
    @State private var loading = false
    @State private var reloadWanted = false

    private var design = ConversationDesign()
    private static let scrollLimit = 6
    private static let scrollHeight: CGFloat = 240

    private var nativeRows: [SessionRow] {
        model.subagents(of: sessionId)
    }

    private var entries: [SessionSubagentEntry] {
        SessionSubagentEntry.entries(
            nativeRows: nativeRows,
            narrative: narrative,
            snapshots: snapshots,
        )
    }

    var body: some View {
        let rows = entries
        VStack(alignment: .leading, spacing: 12) {
            header(rows)
            if rows.count > Self.scrollLimit {
                ScrollView {
                    list(rows)
                }
                .frame(maxHeight: Self.scrollHeight)
            } else {
                list(rows)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionCardMaterial(apple: design.isApple))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagents.card")
        .task(id: sessionId) {
            snapshots = [:]
            pagesRequested = []
            await refresh()
        }
        .onChange(of: nativeRows.map(\.sessionId)) { _, _ in
            Task { await refresh() }
        }
        .onChange(of: model.runningPollTicks) { _, _ in
            Task { await refresh() }
        }
    }

    private func header(_ rows: [SessionSubagentEntry]) -> some View {
        let running = rows.filter { $0.status == .running }.count
        let title = HStack(spacing: 6) {
            Image(systemName: "person.2")
                .font(.caption.weight(.semibold))
                .foregroundStyle(running > 0 ? Theme.accentText : Color.secondary)
            Text("Subagents")
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
            Text(countLine(running: running, total: rows.count))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        return Group {
            if design.isApple, let onCollapse {
                Button(action: onCollapse) { title }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Hide subagents"))
            } else {
                title
            }
        }
    }

    private func countLine(running: Int, total: Int) -> String {
        if running > 0 {
            return String(format: String(localized: "%lld running"), running)
        }
        return String(format: String(localized: "%lld done"), total)
    }

    private func list(_ rows: [SessionSubagentEntry]) -> some View {
        let ticking = rows.contains { $0.status == .running && $0.runningSince != nil }
        return Group {
            if ticking {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    stack(rows, now: context.date)
                }
            } else {
                stack(rows, now: .now)
            }
        }
    }

    private func stack(_ rows: [SessionSubagentEntry], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { entry in
                row(entry, now: now)
            }
        }
    }

    @ViewBuilder
    private func row(_ entry: SessionSubagentEntry, now: Date) -> some View {
        if let target = entry.delegationTarget {
            Button {
                onCollapse?()
                onOpenDelegation(target)
            } label: {
                rowBody(entry, now: now, showsHop: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("subagent.row.\(entry.id)")
        } else {
            rowBody(entry, now: now, showsHop: false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("subagent.row.\(entry.id)")
        }
    }

    private func rowBody(_ entry: SessionSubagentEntry, now: Date, showsHop: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            node(entry.status)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.name)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let tokens = entry.tokens {
                        Text(SubagentFormat.tokens(tokens))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if showsHop {
                        Text("↗")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.accentText)
                    }
                }
                HStack(spacing: 6) {
                    if let status = entry.status {
                        status.label
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(status.tint)
                    }
                    if let time = elapsed(entry, now: now) {
                        Text(TurnIndexFormat.spell(time))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if showsHop {
                        Text(RemoteDelegationPortal.routeTitle(entry.delegationTarget?.route ?? ""))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if entry.delegationTarget?.archived == true {
                        Text("Archived")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .contentShape(.rect)
    }

    @ViewBuilder
    private func node(_ status: SubagentStatus?) -> some View {
        switch status {
        case .running:
            MizarRing(ink: 15, motion: .running)
                .padding(.top, 2)
        case .done:
            Circle()
                .fill(Theme.running.opacity(0.85))
                .frame(width: 9, height: 9)
                .padding(.top, 5)
        case .interrupted:
            Image(systemName: "exclamationmark")
                .font(.system(size: 8, weight: .black))
                .foregroundStyle(.white)
                .frame(width: 13, height: 13)
                .background(Theme.waiting, in: Circle())
                .padding(.top, 3)
        case nil:
            Circle()
                .strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1.5)
                .frame(width: 9, height: 9)
                .padding(.top, 5)
        }
    }

    private func elapsed(_ entry: SessionSubagentEntry, now: Date) -> TimeInterval? {
        if entry.status == .running {
            guard let since = entry.runningSince else { return nil }
            return (entry.spent ?? 0) + max(0, now.timeIntervalSince(since))
        }
        return entry.spent.flatMap { $0 > 0 ? $0 : nil }
    }

    private func refresh() async {
        if loading {
            reloadWanted = true
            return
        }
        loading = true
        await load()
        while reloadWanted {
            reloadWanted = false
            await load()
        }
        loading = false
    }

    private func load() async {
        let children = nativeRows
        guard !children.isEmpty, model.sessionsAreKnown else { return }
        for row in children {
            if Task.isCancelled { return }
            await read(row)
        }
    }

    private func read(_ row: SessionRow) async {
        let held = await model.cachedConversation(for: row.sessionId)
        let heldTurns = settlingStaleRuns(in: held?.turns ?? [])
        let pageStale = heldTurns.contains { $0.isRunning }
        let neverRead = (held?.turns?.isEmpty != false) && !pagesRequested.contains(row.sessionId)
        var pageArrived = false
        if row.running || pageStale || neverRead {
            pagesRequested.insert(row.sessionId)
            let synced = await model.syncConversation(for: row.sessionId)
            pageArrived = !synced.items.isEmpty
        }
        let cached = pageArrived
            ? await model.cachedConversation(for: row.sessionId)
            : held

        var frame = await model.cachedStats(for: row.sessionId)
        if frame == nil || row.running || pageArrived {
            frame = await model.stats(for: row.sessionId)
        }

        let snapshot = SubagentSnapshot(row: row, cached: cached, frame: frame)
        if snapshots[row.sessionId] != snapshot {
            withMizarAnimation(.mizarSmooth) {
                snapshots[row.sessionId] = snapshot
            }
        }
    }
}
