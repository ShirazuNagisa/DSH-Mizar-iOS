//
//  TurnSection.swift
//  DSH-Mizar
//
//  One turn: each user bubble, the process row anchored under it, and the answer.
//

import SwiftUI
import MizarKit

/// Which of a turn's items are its process.
///
/// Kept for the layout tests that name the old fold. The screen no longer
/// draws those items as a second process list: the narrative row is the
/// process, and a turn with no narrative just shows its answer.
enum ConversationProcess {
    /// The ids of the items that are the process.
    static func items(in items: [ConversationItem]) -> Set<String> {
        func isAgent(_ item: ConversationItem) -> Bool {
            if case .message(_, .assistant, _, _) = item { return true }
            return false
        }
        guard let summary = items.lastIndex(where: isAgent) else { return [] }
        return Set(items[..<summary].filter(isAgent).map(\.id))
    }
}

/// One turn: the prompt, the narrative row under it, and the answer.
struct TurnSection: View {
    let turn: ConversationTurn
    /// The session this turn belongs to.
    let sessionId: String
    /// The answer currently being typed, when it belongs to this turn.
    ///
    /// The narrative answer does not use a typewriter. The value is still
    /// accepted so older call sites keep compiling.
    var typingAnswerId: String?
    /// Called when that answer's reveal begins.
    var onAnswerTypingStarted: (String) -> Void = { _ in }
    /// Whether the live stream below the list owns this turn's body.
    ///
    /// The stream is gone. A `true` value no longer hides the answer.
    var suppressBody = false
    /// The process text the relay delivered for this turn, when it has some.
    var stashProcess: StashedReplay?
    /// Whether this row is built, reported to the screen without the index.
    var onRealized: (String, Bool, Int) -> Void = { _, _, _ in }
    /// Narrative rows for the whole session. The turn keeps the ones it anchors.
    var narrative = NarrativeState(sessionId: "")
    /// The next turn's log position, so a later segment is not drawn here.
    var nextAnchorSeq: Int?
    /// Whether an unanchored segment belongs under this turn's last prompt.
    ///
    /// False while a pending outgoing bubble is on screen: that bubble owns
    /// the placeholder that has not been given a log position yet.
    var claimsUnanchoredTail = false
    /// Whether the computer or the socket is unreachable.
    var offline = false
    /// Reserved for the remote portal. iOS-B2 installs the navigation.
    var onTapDelegation: ((DelegationTarget) -> Void)? = nil
    /// A later turn already finished or cancelled compaction, so this turn's
    /// leftover in-flight line must not stay on the history.
    var retireCompacting = false

    @State private var realizationSequence = 0
    @Environment(TurnIndex.self) private var index
    @Environment(PreviewCenter.self) private var preview
    private var design = ConversationDesign()

    private func reportRealized(_ built: Bool) {
        realizationSequence &+= 1
        let sequence = realizationSequence
        Task { @MainActor in
            index.setRealized(turn.id, built, for: sessionId)
            onRealized(turn.id, built, sequence)
        }
    }

    /// A status-less group of notices. It gets its lines, not a process row.
    private var isNoticeOnly: Bool {
        turn.prompts.isEmpty && !turn.steps.isEmpty && turn.steps.allSatisfy { item in
            if case .notice = item { return true }
            return false
        }
    }

    private func isUser(_ item: ConversationItem) -> Bool {
        if case .message(_, .user, _, _) = item { return true }
        return false
    }

    private func isAssistant(_ item: ConversationItem) -> Bool {
        if case .message(_, .assistant, _, _) = item { return true }
        return false
    }

    var body: some View {
        let rows = layout
        VStack(alignment: .leading, spacing: design.isApple ? 8 : 10) {
            ForEach(rows) { row in
                switch row.kind {
                case .item(let item, let assistant):
                    ConversationRow(
                        item: item,
                        typing: assistant && item.id == typingAnswerId,
                        onTypingStarted: { onAnswerTypingStarted(item.id) },
                    )
                    .transition(.rise(distance: 14, blur: 6))
                case .narrative(let segments):
                    column(segments)
                }
            }
            DeliveredFilesRow(turn: turn, sessionId: sessionId)
            toolbar
        }
        .padding(.bottom, design.isApple ? ConversationAppleMetrics.turnGapExtra : 0)
        .accessibilityIdentifier("turn.\(turn.id)")
        .environment(\.openDeliveredFile) { path in
            reveal(DeliveredFile(path: path), in: sessionId, preview: preview)
        }
        .environment(\.conversationSessionId, sessionId)
        .animation(.mizarSmooth, value: turn.steps.count)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(Color.accentColor.opacity(index.glowing == turn.id ? 0.1 : 0))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(index.glowing == turn.id ? 0.35 : 0), lineWidth: 1)
                }
                .padding(.horizontal, -10)
                .padding(.vertical, -8)
                .allowsHitTesting(false)
        }
        .onAppear { reportRealized(true) }
        .onScrollVisibilityChange(threshold: 0.25) { visible in
            Task { @MainActor in index.setVisible(turn.id, visible, for: sessionId) }
        }
        .onDisappear {
            reportRealized(false)
            Task { @MainActor in index.setVisible(turn.id, false, for: sessionId) }
        }
    }

    /// One row of the turn, in reading order. Built before the view so a
    /// segment is anchored once and is not drawn again at the bottom.
    private struct LayoutRow: Identifiable {
        enum Kind {
            case item(ConversationItem, assistant: Bool)
            case narrative([TurnNarrativeSegment])
        }

        var id: String
        var kind: Kind
    }

    private var layout: [LayoutRow] {
        let items = ConversationNoticeFold.fold(
            ConversationNoticeFold.retiringCompacting(
                turn.orderedItems,
                becauseLaterSettled: retireCompacting,
            ),
        )
        let userIndexes = items.indices.filter { isUser(items[$0]) }
        let lastUser = userIndexes.last
        var rendered = Set<String>()
        var rows: [LayoutRow] = []

        if userIndexes.isEmpty, !isNoticeOnly {
            let leading = segments(
                from: turn.orderSeq,
                until: nextAnchorSeq,
                claimTail: claimsUnanchoredTail,
            )
            if !leading.isEmpty {
                rendered.formUnion(leading.map(\.segmentId))
                rows.append(LayoutRow(id: "narrative-leading", kind: .narrative(leading)))
            }
        }

        for index in items.indices {
            let item = items[index]
            if isUser(item) {
                rows.append(LayoutRow(id: item.id, kind: .item(item, assistant: false)))
                let matched = segments(
                    from: item.seq ?? turn.orderSeq,
                    until: nextBoundary(after: index, in: items),
                    claimTail: claimsUnanchoredTail && index == lastUser,
                ).filter { !rendered.contains($0.segmentId) }
                if !matched.isEmpty {
                    rendered.formUnion(matched.map(\.segmentId))
                    rows.append(LayoutRow(id: "narrative-\(item.id)", kind: .narrative(matched)))
                }
            } else if isAssistant(item) {
                if showsHistoryAnswer(rendered: rendered) {
                    rows.append(LayoutRow(id: item.id, kind: .item(item, assistant: true)))
                }
            } else {
                rows.append(LayoutRow(id: item.id, kind: .item(item, assistant: false)))
            }
        }

        if !userIndexes.isEmpty {
            let leftovers = segments(
                from: turn.orderSeq,
                until: nextAnchorSeq,
                claimTail: claimsUnanchoredTail,
            ).filter { !rendered.contains($0.segmentId) }
            if !leftovers.isEmpty {
                rows.append(LayoutRow(id: "narrative-rest", kind: .narrative(leftovers)))
            }
        }
        _ = stashProcess
        return rows
    }

    private func column(_ segments: [TurnNarrativeSegment]) -> some View {
        NarrativeSegmentColumn(
            segments: segments,
            answers: answersHidingTruncatedPrefixes(in: segments),
            offline: offline,
            onTapDelegation: onTapDelegation,
        )
    }

    /// The log position of the next user message, or the next turn.
    private func nextBoundary(after index: Int, in items: [ConversationItem]) -> Int? {
        let rest = items.index(after: index)..<items.endIndex
        if let next = rest.first(where: { isUser(items[$0]) }) {
            return items[next].seq ?? nextAnchorSeq
        }
        return nextAnchorSeq
    }

    /// Segments whose anchor sits in `[anchor, next)`.
    private func segments(from anchor: Int?, until next: Int?, claimTail: Bool) -> [TurnNarrativeSegment] {
        guard let anchor else {
            guard claimTail, next == nil else { return [] }
            return narrative.segments
                .filter { $0.anchorSeq == nil && claimsThisTurn($0) }
                .sorted(by: TurnNarrativeSegment.readingOrder)
        }
        var matched = NarrativeFlow.segments(anchorSeq: anchor, nextAnchorSeq: next, in: narrative.segments)
        matched.removeAll { segment in
            guard segment.anchorSeq == nil else { return false }
            guard claimTail else { return true }
            return !claimsThisTurn(segment)
        }
        return matched
    }

    /// An unanchored row belongs here only when it is this turn's own tail, not an older turn's leftover.
    private func claimsThisTurn(_ segment: TurnNarrativeSegment) -> Bool {
        NarrativeFlow.claimsUnanchored(
            segment,
            forTurn: turn.turn,
            turnStartedAt: turn.startedAt,
        )
    }

    /// History text stays when this turn has no narrative answer to replace it.
    ///
    /// A live segment with an empty answer hides the assistant line, so a
    /// half-written monologue is not drawn as the reply. Once the narrative
    /// answer has text, that view is the reply and the history line would
    /// only repeat it. A settled turn keeps the history line when that text
    /// is only a truncated prefix of the persisted reply.
    private func showsHistoryAnswer(rendered: Set<String>) -> Bool {
        guard !suppressBody else { return false }
        let owned = narrative.segments.filter { rendered.contains($0.segmentId) }
        guard !owned.isEmpty else { return true }
        let streamingEmpty = owned.contains { segment in
            let text = narrative.answers[segment.segmentId]?.text ?? ""
            return segment.isLive && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if streamingEmpty { return false }
        let coversHistory = owned.contains { segment in
            let text = narrative.answers[segment.segmentId]?.text ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return !narrativeAnswerIsTruncatedPrefix(text)
        }
        return !coversHistory
    }

    /// The newest non-empty assistant message persisted on this turn.
    private var latestHistoryAssistantText: String? {
        latestHistoryAssistant?.text
    }

    private var latestHistoryAssistant: (text: String, at: Date)? {
        for item in turn.steps.reversed() {
            if case .message(_, .assistant, let text, let at) = item,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (text, at)
            }
        }
        return nil
    }

    /// Segments that this turn draws, including an unanchored tail it is allowed to claim.
    private var turnOwnedSegments: [TurnNarrativeSegment] {
        segments(from: turn.orderSeq, until: nextAnchorSeq, claimTail: claimsUnanchoredTail)
    }

    /// The turn has finished and none of its process rows are still live.
    private var defendsTruncatedNarrativeAnswer: Bool {
        guard turn.endSeq != nil, !turn.isRunning else { return false }
        return !turnOwnedSegments.contains(where: \.isLive)
    }

    private func narrativeAnswerIsTruncatedPrefix(_ text: String) -> Bool {
        guard defendsTruncatedNarrativeAnswer, let history = latestHistoryAssistantText else { return false }
        return NarrativeFlow.isTruncatedPrefix(text, of: history)
    }

    /// Drops a mid-stream narrative prefix so the settled history line is the reply.
    private func answersHidingTruncatedPrefixes(
        in segments: [TurnNarrativeSegment],
    ) -> [String: NarrativeAnswerState] {
        guard defendsTruncatedNarrativeAnswer else { return narrative.answers }
        var answers = narrative.answers
        for segment in segments {
            guard let text = answers[segment.segmentId]?.text,
                  narrativeAnswerIsTruncatedPrefix(text) else { continue }
            answers[segment.segmentId] = nil
        }
        return answers
    }

    @ViewBuilder private var toolbar: some View {
        if turn.endSeq != nil, !turn.isRunning, !turn.isEndInferred,
           let response = settledResponse {
            TurnResponseToolbar(
                turn: turn,
                sessionId: sessionId,
                text: response.text,
                at: response.at,
            )
        }
    }

    /// The reply the toolbar copies: the narrative answer when it has one,
    /// otherwise the history line. A truncated prefix is not the reply.
    private var settledResponse: (text: String, at: Date)? {
        let owned = turnOwnedSegments
        if let segment = owned.last(where: { segment in
            guard let answer = narrative.answers[segment.segmentId], answer.final else { return false }
            guard !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return !narrativeAnswerIsTruncatedPrefix(answer.text)
        }),
           let answer = narrative.answers[segment.segmentId] {
            let at = segment.endedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? turn.endedAt ?? Date()
            return (answer.text, at)
        }
        return latestHistoryAssistant
    }
}

/// One rail around a whole block of process, for layout tests and any
/// caller that still wants the thin stroke without the narrative drawer.
struct ProcessTrack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, ConversationAppleMetrics.processInset + ConversationAppleMetrics.processRail + 10)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: ConversationAppleMetrics.processRail)
                    .padding(.leading, ConversationAppleMetrics.processInset)
            }
    }
}
