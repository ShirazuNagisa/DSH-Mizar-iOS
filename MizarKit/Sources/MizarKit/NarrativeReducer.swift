//
//  NarrativeReducer.swift
//  MizarKit
//
//  Pure narrative reductions: dance-B partitioning, same-target grouping,
//  live event application, and which segment hangs under which prompt.
//

import Foundation

/// Dance B and the lightweight same-target merge.
public enum NarrativeFlow {
    /// Short actions that finish inside this window keep their original order.
    public static let batchWindowMs: Int64 = 150

    /// Split settled rows from the ones still running.
    ///
    /// Settled rows stay above, in completion order. A burst of short actions
    /// that finish together keeps the order they appeared in, so the list does
    /// not jump. Running rows stay at the bottom, oldest start first.
    public static func partition(_ items: [NarrativeAction]) -> NarrativeFlowPartition {
        let indexed = items.enumerated().map { Indexed(index: $0.offset, action: $0.element) }
        let settled = indexed.filter { $0.action.status != .running }
        let active = indexed.filter { $0.action.status == .running }
        let completed = stableSettle(settled).map(\.action)
        let cluster = active.sorted { lhs, rhs in
            let left = lhs.action.startedAt ?? Int64.max
            let right = rhs.action.startedAt ?? Int64.max
            if left != right { return left < right }
            return lhs.index < rhs.index
        }.map(\.action)
        return NarrativeFlowPartition(completedFlow: completed, activeCluster: cluster)
    }

    /// Fold repeated trivial work on one target into a single `.group`.
    ///
    /// Server-built groups, remote rows and sub-agent rows are left alone.
    /// Two inputs produce the same groups: the first child's index is where
    /// the group sits, and children keep their original order.
    public static func coalesce(_ items: [NarrativeAction]) -> [NarrativeAction] {
        var buckets: [String: [Int]] = [:]
        for (index, item) in items.enumerated() {
            guard item.kind != .group, item.delegation == nil,
                  item.kind != .remote, item.kind != .subagent,
                  let target = item.target?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !target.isEmpty,
                  trivial.contains(item.kind)
            else { continue }
            buckets[target, default: []].append(index)
        }
        var consumed = Set<Int>()
        var groups: [Int: NarrativeAction] = [:]
        for (target, indices) in buckets where indices.count >= 2 {
            let children = indices.map { items[$0] }
            groups[indices[0]] = makeGroup(target: target, children: children)
            consumed.formUnion(indices)
        }
        var result: [NarrativeAction] = []
        result.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            if let group = groups[index] {
                result.append(group)
            } else if !consumed.contains(index) {
                result.append(item)
            }
        }
        return result
    }

    /// Group, then partition. The order the drawer draws.
    public static func present(_ items: [NarrativeAction]) -> NarrativeFlowPartition {
        partition(coalesce(items))
    }

    /// One item the turn layout can place without knowing how it is drawn.
    public struct NarrativeTurnLayoutItem: Sendable, Equatable {
        public enum Role: Sendable, Equatable {
            case user
            case assistant
            case other
        }

        public var id: String
        public var seq: Int?
        public var role: Role

        public init(id: String, seq: Int?, role: Role) {
            self.id = id
            self.seq = seq
            self.role = role
        }
    }

    /// Reading order of one turn: user bubbles, the process row under each, then the answer.
    public struct NarrativeTurnLayout: Sendable, Equatable {
        public enum Row: Sendable, Equatable {
            case item(id: String)
            case narrative(id: String, segmentIds: [String])
        }

        public var rows: [Row]
        /// Every segment that belongs to this turn, including one not yet given its own row.
        public var ownedSegmentIds: Set<String>

        public init(rows: [Row], ownedSegmentIds: Set<String>) {
            self.rows = rows
            self.ownedSegmentIds = ownedSegmentIds
        }
    }

    /// Place each process row under the user bubble it belongs to, and never after the answer.
    ///
    /// Turn numbers win over log positions. A segment whose turn differs is not
    /// this turn's, even when a `Double`-rounded `orderSeq` puts its anchor
    /// inside this turn's window. A segment whose turn matches stays here even
    /// when the cached `orderSeq` or user `seq` was rounded upward past the
    /// anchor. Segments that still have no turn number keep the seq window,
    /// and the first user bubble's lower bound is the lesser of the turn start
    /// and that bubble's seq so a TurnStart anchor is not left over.
    ///
    /// Anything that belongs and was not placed under a bubble is inserted at
    /// the last user bubble's process slot, which is before that bubble's answer.
    public static func layoutTurn(
        turnNumber: Int?,
        orderSeq: Int?,
        items: [NarrativeTurnLayoutItem],
        segments: [TurnNarrativeSegment],
        nextAnchorSeq: Int?,
        claimsUnanchoredTail: Bool,
        turnStartedAt: Date?,
        isNoticeOnly: Bool,
    ) -> NarrativeTurnLayout {
        let userIndexes = items.indices.filter { items[$0].role == .user }
        let owned = segments.filter { segment in
            owns(
                segment,
                turnNumber: turnNumber,
                orderSeq: orderSeq,
                items: items,
                userIndexes: userIndexes,
                nextAnchorSeq: nextAnchorSeq,
                claimsUnanchoredTail: claimsUnanchoredTail,
                turnStartedAt: turnStartedAt,
            )
        }
        var placed = Set<String>()
        var rows: [NarrativeTurnLayout.Row] = []

        func take(_ matched: [TurnNarrativeSegment], id: String) {
            let fresh = matched
                .filter { placed.insert($0.segmentId).inserted }
                .sorted(by: TurnNarrativeSegment.readingOrder)
            guard !fresh.isEmpty else { return }
            rows.append(.narrative(id: id, segmentIds: fresh.map(\.segmentId)))
        }

        if userIndexes.isEmpty, !isNoticeOnly {
            take(owned, id: "narrative-leading")
        }

        var lastUserSlot: Int?
        var lastUserId: String?
        for index in items.indices {
            let item = items[index]
            switch item.role {
            case .user:
                rows.append(.item(id: item.id))
                let isFirst = index == userIndexes.first
                let isLast = index == userIndexes.last
                let matched = segments.filter { segment in
                    matchesUser(
                        segment,
                        item: item,
                        isFirst: isFirst,
                        isLast: isLast,
                        nextBoundary: nextUserBoundary(after: index, in: items, nextAnchorSeq: nextAnchorSeq),
                        turnNumber: turnNumber,
                        orderSeq: orderSeq,
                        claimsUnanchoredTail: claimsUnanchoredTail,
                        turnStartedAt: turnStartedAt,
                    )
                }
                take(matched, id: "narrative-\(item.id)")
                lastUserSlot = rows.count
                lastUserId = item.id
            case .assistant, .other:
                rows.append(.item(id: item.id))
            }
        }

        if let lastUserSlot, let lastUserId {
            let leftovers = owned
                .filter { !placed.contains($0.segmentId) }
                .sorted(by: TurnNarrativeSegment.readingOrder)
            if !leftovers.isEmpty {
                let ids = leftovers.map(\.segmentId)
                if lastUserSlot > 0,
                   case .narrative(let id, var existing) = rows[lastUserSlot - 1],
                   id == "narrative-\(lastUserId)" {
                    existing.append(contentsOf: ids)
                    let ordered = existing.compactMap { segmentId in
                        segments.first { $0.segmentId == segmentId }
                    }.sorted(by: TurnNarrativeSegment.readingOrder).map(\.segmentId)
                    rows[lastUserSlot - 1] = .narrative(id: id, segmentIds: ordered)
                } else {
                    rows.insert(.narrative(id: "narrative-\(lastUserId)", segmentIds: ids), at: lastUserSlot)
                }
            }
        }

        return NarrativeTurnLayout(
            rows: rows,
            ownedSegmentIds: Set(owned.map(\.segmentId)),
        )
    }

    /// Segments that belong between this prompt and the next one.
    public static func segments(
        anchorSeq: Int?,
        nextAnchorSeq: Int?,
        in segments: [TurnNarrativeSegment],
    ) -> [TurnNarrativeSegment] {
        guard let anchorSeq else { return [] }
        return segments
            .filter { segment in
                if let segmentAnchor = segment.anchorSeq {
                    guard segmentAnchor >= anchorSeq else { return false }
                    if let nextAnchorSeq, segmentAnchor >= nextAnchorSeq { return false }
                    return true
                }
                // Just sent, and the log has not given it a position yet.
                // It belongs with the open tail, not with a closed range.
                return nextAnchorSeq == nil
            }
            .sorted(by: TurnNarrativeSegment.readingOrder)
    }

    /// Merge two narrative lists. A segment id in `fresh` replaces the cached copy.
    ///
    /// `nil` on both sides stays `nil`, so a cache that never had a narrative
    /// is not rewritten into an empty array.
    public static func union(
        _ cached: [TurnNarrativeSegment]?,
        _ fresh: [TurnNarrativeSegment]?,
    ) -> [TurnNarrativeSegment]? {
        guard cached != nil || fresh != nil else { return nil }
        var byId: [String: TurnNarrativeSegment] = [:]
        var order: [String] = []
        for segment in (cached ?? []) + (fresh ?? []) {
            if byId[segment.segmentId] == nil {
                order.append(segment.segmentId)
            }
            byId[segment.segmentId] = segment
        }
        return order.compactMap { byId[$0] }
    }

    /// Whether `narrativeText` is a truncated mid-stream prefix of a longer completed `historyText`.
    public static func isTruncatedPrefix(_ narrativeText: String, of historyText: String) -> Bool {
        let narrativeTrimmed = narrativeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let historyTrimmed = historyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !narrativeTrimmed.isEmpty, !historyTrimmed.isEmpty else { return false }
        return historyTrimmed.count > narrativeTrimmed.count && historyTrimmed.hasPrefix(narrativeTrimmed)
    }

    /// Whether an unanchored (`anchorSeq == nil`) segment legitimately belongs to the tail turn.
    public static func claimsUnanchored(
        _ segment: TurnNarrativeSegment,
        forTurn turnNumber: Int?,
        turnStartedAt: Date?,
    ) -> Bool {
        if segment.anchorSeq != nil { return false }
        if let segmentTurn = segment.turn, let turnNumber, segmentTurn != turnNumber {
            return false
        }
        if segment.isLive { return true }
        if let turnStartedAt, segment.startedAt > 0 {
            let earliest = Int64((turnStartedAt.timeIntervalSince1970 - 120) * 1000)
            guard segment.startedAt >= earliest else { return false }
        }
        return true
    }

    /// Whether the narrative state genuinely represents live in-flight work for the session.
    public static func isSessionLive(
        _ state: NarrativeState,
        latestTurn: ConversationTurn?,
        sessionRunning: Bool?,
    ) -> Bool {
        let ordered = state.orderedSegments
        let liveSegments = ordered.filter(\.isLive)
        guard !liveSegments.isEmpty else { return false }
        if sessionRunning == true { return true }
        if let latestTurn, latestTurn.endSeq != nil, !latestTurn.isRunning, !latestTurn.isEndInferred {
            return liveSegments.contains { segment in
                !isSupersededLiveSegment(segment, in: ordered, latestTurn: latestTurn)
            }
        }
        return true
    }

    /// A live row left behind by an older turn, or already followed by this turn's settled work.
    private static func isSupersededLiveSegment(
        _ segment: TurnNarrativeSegment,
        in ordered: [TurnNarrativeSegment],
        latestTurn: ConversationTurn,
    ) -> Bool {
        if let segmentTurn = segment.turn, let turn = latestTurn.turn, segmentTurn < turn {
            return true
        }
        if let anchor = segment.anchorSeq, let orderSeq = latestTurn.orderSeq, anchor < orderSeq {
            return true
        }
        if isFreshLocalPending(segment, after: latestTurn.endedAt) { return false }
        guard let index = ordered.firstIndex(where: { $0.segmentId == segment.segmentId }) else {
            return false
        }
        return ordered.dropFirst(index + 1).contains { later in
            guard !later.isLive else { return false }
            let turnCovers = later.turn != nil && latestTurn.turn != nil && later.turn! >= latestTurn.turn!
            let anchorCovers = later.anchorSeq != nil
                && latestTurn.orderSeq != nil
                && later.anchorSeq! >= latestTurn.orderSeq!
            return turnCovers || anchorCovers
        }
    }

    /// An optimistic send that started after the latest turn had already ended.
    private static func isFreshLocalPending(_ segment: TurnNarrativeSegment, after endedAt: Date?) -> Bool {
        guard segment.segmentId.hasPrefix("local-pending-"), let endedAt else { return false }
        let endedMs = Int64((endedAt.timeIntervalSince1970 * 1000).rounded())
        return segment.startedAt > endedMs
    }

    private static func sameTurn(_ segment: TurnNarrativeSegment, turnNumber: Int?) -> Bool {
        guard let segmentTurn = segment.turn, let turnNumber else { return false }
        return segmentTurn == turnNumber
    }

    private static func turnMismatch(_ segment: TurnNarrativeSegment, turnNumber: Int?) -> Bool {
        guard let segmentTurn = segment.turn, let turnNumber else { return false }
        return segmentTurn != turnNumber
    }

    private static func nextUserBoundary(
        after index: Int,
        in items: [NarrativeTurnLayoutItem],
        nextAnchorSeq: Int?,
    ) -> Int? {
        let rest = items.index(after: index)..<items.endIndex
        if let next = rest.first(where: { items[$0].role == .user }) {
            return items[next].seq ?? nextAnchorSeq
        }
        return nextAnchorSeq
    }

    private static func matchesUser(
        _ segment: TurnNarrativeSegment,
        item: NarrativeTurnLayoutItem,
        isFirst: Bool,
        isLast: Bool,
        nextBoundary: Int?,
        turnNumber: Int?,
        orderSeq: Int?,
        claimsUnanchoredTail: Bool,
        turnStartedAt: Date?,
    ) -> Bool {
        if turnMismatch(segment, turnNumber: turnNumber) { return false }
        if segment.anchorSeq == nil {
            guard isLast, claimsUnanchoredTail else { return false }
            return claimsUnanchored(segment, forTurn: turnNumber, turnStartedAt: turnStartedAt)
        }
        let anchor = segment.anchorSeq!
        if sameTurn(segment, turnNumber: turnNumber), isFirst {
            if let nextBoundary, anchor >= nextBoundary { return false }
            return true
        }
        let lower: Int? = if isFirst {
            [orderSeq, item.seq].compactMap { $0 }.min()
        } else {
            item.seq ?? orderSeq
        }
        if let lower, anchor < lower { return false }
        if let nextBoundary, anchor >= nextBoundary { return false }
        return lower != nil
    }

    private static func owns(
        _ segment: TurnNarrativeSegment,
        turnNumber: Int?,
        orderSeq: Int?,
        items: [NarrativeTurnLayoutItem],
        userIndexes: [Int],
        nextAnchorSeq: Int?,
        claimsUnanchoredTail: Bool,
        turnStartedAt: Date?,
    ) -> Bool {
        if turnMismatch(segment, turnNumber: turnNumber) { return false }
        if segment.anchorSeq == nil {
            guard claimsUnanchoredTail else { return false }
            return claimsUnanchored(segment, forTurn: turnNumber, turnStartedAt: turnStartedAt)
        }
        if sameTurn(segment, turnNumber: turnNumber) { return true }
        let anchor = segment.anchorSeq!
        let lower: Int? = {
            guard let first = userIndexes.first else { return orderSeq }
            return [orderSeq, items[first].seq].compactMap { $0 }.min()
        }()
        if let lower, anchor < lower { return false }
        if let nextAnchorSeq, anchor >= nextAnchorSeq { return false }
        return lower != nil
    }

    private static let trivial: Set<NarrativeActionKind> = [
        .read, .write, .edit, .search, .command, .browser, .tool,
    ]

    private struct Indexed {
        var index: Int
        var action: NarrativeAction
    }

    private static func stableSettle(_ items: [Indexed]) -> [Indexed] {
        let byCompletion = items.sorted { lhs, rhs in
            let left = lhs.action.endedAt ?? lhs.action.startedAt ?? 0
            let right = rhs.action.endedAt ?? rhs.action.startedAt ?? 0
            if left != right { return left < right }
            return lhs.index < rhs.index
        }
        var batches: [[Indexed]] = []
        for item in byCompletion {
            if let last = batches.last, belongs(item, with: last) {
                batches[batches.count - 1].append(item)
            } else {
                batches.append([item])
            }
        }
        return batches.flatMap { batch in
            batch.sorted { $0.index < $1.index }
        }
    }

    /// A short action joins the open batch when it finishes in the same instant
    /// and overlapped the work already in that batch.
    private static func belongs(_ item: Indexed, with batch: [Indexed]) -> Bool {
        guard !item.action.longRunning, batch.allSatisfy({ !$0.action.longRunning }) else { return false }
        guard let end = item.action.endedAt else { return false }
        let ends = batch.compactMap(\.action.endedAt)
        guard let earliest = ends.min(), let latest = ends.max() else { return false }
        guard end >= earliest, end - earliest <= batchWindowMs, end - latest <= batchWindowMs else {
            return false
        }
        let start = item.action.startedAt ?? end
        return start <= latest
    }

    private static func makeGroup(target: String, children: [NarrativeAction]) -> NarrativeAction {
        let chinese = children.contains { containsHan($0.presentText) || containsHan($0.pastText) }
        let kind = dominantKind(children)
        let count = children.count
        let running = children.contains { $0.status == .running }
        let status = groupStatus(children)
        let verb = verb(kind, chinese: chinese, count: count, target: target)
        let added = children.compactMap(\.addedLines).reduce(0, +)
        let deleted = children.compactMap(\.deletedLines).reduce(0, +)
        let started = children.compactMap(\.startedAt).min()
        let ended = children.compactMap(\.endedAt).max()
        return NarrativeAction(
            id: "group:" + children.map(\.id).joined(separator: "+"),
            kind: .group,
            status: status,
            presentText: verb.present,
            pastText: verb.past,
            target: target,
            fileExt: children.compactMap(\.fileExt).first,
            lineRange: nil,
            addedLines: added > 0 ? added : nil,
            deletedLines: deleted > 0 ? deleted : nil,
            startedAt: started,
            endedAt: running ? nil : ended,
            longRunning: children.contains(where: \.longRunning),
            delegation: nil,
            children: children,
        )
    }

    private static func groupStatus(_ children: [NarrativeAction]) -> NarrativeActionStatus {
        if children.contains(where: { $0.status == .running }) { return .running }
        if children.contains(where: { $0.status == .failed }) { return .failed }
        if children.contains(where: { $0.status == .rejected }) { return .rejected }
        if children.contains(where: { $0.status == .interrupted }) { return .interrupted }
        return .done
    }

    private static func dominantKind(_ children: [NarrativeAction]) -> NarrativeActionKind {
        var counts: [NarrativeActionKind: Int] = [:]
        for child in children {
            counts[child.kind, default: 0] += 1
        }
        return counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key.rawValue > rhs.key.rawValue
        }?.key ?? .tool
    }

    private static func verb(
        _ kind: NarrativeActionKind,
        chinese: Bool,
        count: Int,
        target: String,
    ) -> (present: String, past: String) {
        if chinese {
            let (presentVerb, pastVerb) = switch kind {
            case .read, .search: ("查阅", "查阅")
            case .write, .edit: ("修改", "修改")
            case .command: ("运行", "运行")
            case .browser: ("查看", "查看")
            default: ("处理", "处理")
            }
            return (
                "正在多处\(presentVerb) \(target)（\(count) 处）",
                "已\(pastVerb) \(target)（\(count) 处）",
            )
        }
        let (presentVerb, pastVerb) = switch kind {
        case .read, .search: ("Reading", "Read")
        case .write, .edit: ("Editing", "Edited")
        case .command: ("Running", "Ran")
        case .browser: ("Opening", "Opened")
        default: ("Working through", "Worked through")
        }
        return (
            "\(presentVerb) \(target) (\(count))",
            "\(pastVerb) \(target) (\(count))",
        )
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}

/// Applies narrative events onto one session.
public struct NarrativeStore: Sendable, Equatable {
    public private(set) var state: NarrativeState

    public init(state: NarrativeState) {
        self.state = state
    }

    public init(sessionId: String) {
        self.state = NarrativeState(sessionId: sessionId)
    }

    public mutating func apply(_ event: NarrativeEvent) {
        state = NarrativeReducer.reduce(state, event)
    }

    /// A dropped link keeps the list and says the row is interrupted.
    public mutating func markLinkInterrupted(focus: String) {
        state = NarrativeReducer.markLinkInterrupted(state, focus: focus)
    }
}

/// The pure event rules.
public enum NarrativeReducer {
    public static func reduce(_ state: NarrativeState, _ event: NarrativeEvent) -> NarrativeState {
        switch event {
        case .update(let update):
            return applyUpdate(state, update)
        case .answer(let answer):
            return applyAnswer(state, answer)
        case .snapshot(let snapshot):
            return applySnapshot(state, snapshot)
        }
    }

    /// Decode one server event, or `nil` when the name is not a narrative event.
    public static func decode(name: String, data: JSONValue) -> NarrativeEvent? {
        switch name {
        case "narrative.update":
            guard let update = try? data.decoded(as: NarrativeUpdateEvent.self) else { return nil }
            return .update(update)
        case "narrative.answer":
            guard let answer = try? data.decoded(as: NarrativeAnswerEvent.self) else { return nil }
            return .answer(answer)
        default:
            return nil
        }
    }

    public static func markLinkInterrupted(_ state: NarrativeState, focus: String) -> NarrativeState {
        var next = state
        next.segments = state.segments.map { segment in
            guard segment.isLive else { return segment }
            var copy = segment
            copy.phase = .interrupted
            if !focus.isEmpty { copy.focus = focus }
            return copy
        }
        return next
    }

    private static func applyUpdate(_ state: NarrativeState, _ update: NarrativeUpdateEvent) -> NarrativeState {
        guard update.sessionId == state.sessionId else { return state }
        guard update.revision >= state.revision else { return state }
        var next = state
        next.revision = update.revision
        if let index = next.segments.firstIndex(where: { $0.segmentId == update.segment.segmentId }) {
            next.segments[index] = update.segment
        } else {
            next.segments.append(update.segment)
        }
        next.segments = next.orderedSegments
        if let provenance = update.provenance {
            next.provenance = provenance
        }
        return next
    }

    private static func applyAnswer(_ state: NarrativeState, _ answer: NarrativeAnswerEvent) -> NarrativeState {
        guard answer.sessionId == state.sessionId else { return state }
        var next = state
        var current = next.answers[answer.segmentId] ?? NarrativeAnswerState(
            segmentId: answer.segmentId,
            turn: answer.turn,
            text: "",
            final: false,
        )
        if answer.full {
            current.text = answer.delta
        } else {
            current.text += answer.delta
        }
        current.final = current.final || answer.final
        current.turn = answer.turn ?? current.turn
        next.answers[answer.segmentId] = current
        return next
    }

    private static func applySnapshot(_ state: NarrativeState, _ snapshot: SessionNarrativeSnapshot) -> NarrativeState {
        guard snapshot.sessionId == state.sessionId else { return state }
        guard snapshot.revision >= state.revision else { return state }
        var next = state
        next.revision = snapshot.revision
        next.segments = NarrativeState(
            sessionId: snapshot.sessionId,
            segments: snapshot.segments,
        ).orderedSegments
        if let provenance = snapshot.provenance {
            next.provenance = provenance
        }
        if let active = snapshot.activeAnswer {
            next = applyAnswer(next, active)
        }
        return next
    }
}
