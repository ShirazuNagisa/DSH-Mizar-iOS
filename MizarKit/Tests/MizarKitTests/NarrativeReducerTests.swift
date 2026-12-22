//
//  NarrativeReducerTests.swift
//  MizarKitTests
//
//  The narrative wire and the reductions that hang a process row under a prompt.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Narrative wire and reductions")
struct NarrativeReducerTests {
    @Test("nullable lineage fields decode, and a missing archived flag is false")
    func lineageDecodesNulls() throws {
        let target = try decode(
            DelegationTarget.self,
            #"{"delegationId":"d1","route":"local","targetHostId":null,"targetHostName":"这台手机","targetEngine":"local","targetSessionId":"s2"}"#,
        )
        #expect(target.targetHostId == nil)
        #expect(target.archived == false)

        let omittedHost = try decode(
            DelegationTarget.self,
            #"{"delegationId":"d1","route":"local","targetHostName":"这台手机","targetEngine":"local","targetSessionId":"s2","archived":true}"#,
        )
        #expect(omittedHost.targetHostId == nil)
        #expect(omittedHost.archived == true)

        let provenance = try decode(
            DelegationProvenance.self,
            #"{"delegationId":"d1","route":"local","callerHostId":"h","callerHostName":"phone","callerEngine":"local","callerSessionId":"s","callerTitle":null}"#,
        )
        #expect(provenance.callerTitle == nil)
        #expect(provenance.promptPreview == nil)
    }

    @Test("a segment may omit its turn and anchor, and an answer full flag is a bool")
    func segmentAndAnswerDecode() throws {
        let segment = try decode(
            TurnNarrativeSegment.self,
            #"{"segmentId":"seg","phase":"starting","focus":"正在理解你的请求…","startedAt":10,"turn":null}"#,
        )
        #expect(segment.turn == nil)
        #expect(segment.anchorSeq == nil)
        #expect(segment.items.isEmpty)

        let appended = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","delta":"已","full":false,"final":false}"#,
        )
        #expect(appended.full == false)
        #expect(appended.final == false)
        #expect(appended.turn == nil)
        #expect(appended.delta == "已")

        let replaced = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","turn":2,"delta":"全部","full":true,"final":true}"#,
        )
        #expect(replaced.full == true)
        #expect(replaced.final == true)
        #expect(replaced.turn == 2)

        let missingFlag = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","delta":"keep","final":true}"#,
        )
        #expect(missingFlag.full == false)
        #expect(missingFlag.final == true)
        #expect(missingFlag.delta == "keep")

        let nullFlag = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","delta":"keep","full":null,"final":null}"#,
        )
        #expect(nullFlag.full == false)
        #expect(nullFlag.final == false)

        // A host that still puts the whole answer in a string `full` is one replacement.
        let legacy = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","delta":"old","full":"replacement text","final":false}"#,
        )
        #expect(legacy.full == true)
        #expect(legacy.delta == "replacement text")

        let emptyString = try decode(
            NarrativeAnswerEvent.self,
            #"{"sessionId":"s","segmentId":"seg","delta":"keep","full":"","final":false}"#,
        )
        #expect(emptyString.full == false)
        #expect(emptyString.delta == "keep")

        let encoded = try JSONDecoder().decode(
            JSONValue.self,
            from: JSONEncoder().encode(NarrativeAnswerEvent(sessionId: "s", segmentId: "seg", delta: "x", full: true, final: false)),
        )
        #expect(encoded["full"]?.boolValue == true)
        #expect(encoded["final"]?.boolValue == false)
    }

    @Test("answer events append, then a full flag replaces, and the wrong session is ignored")
    func answerAppendsThenReplaces() throws {
        var store = NarrativeStore(sessionId: "s")
        let value = try jsonValue(#"{"sessionId":"s","segmentId":"seg","delta":"已","full":false,"final":false}"#)
        store.apply(try #require(NarrativeReducer.decode(name: "narrative.answer", data: value)))
        store.apply(.answer(NarrativeAnswerEvent(sessionId: "s", segmentId: "seg", delta: "修好", full: false, final: false)))
        #expect(store.state.answers["seg"]?.text == "已修好")
        #expect(store.state.answers["seg"]?.final == false)

        store.apply(.answer(NarrativeAnswerEvent(sessionId: "s", segmentId: "seg", delta: "全部替换", full: true, final: true)))
        #expect(store.state.answers["seg"]?.text == "全部替换")
        #expect(store.state.answers["seg"]?.final == true)

        store.apply(.answer(NarrativeAnswerEvent(sessionId: "other", segmentId: "seg", delta: "no", full: true, final: true)))
        #expect(store.state.answers["seg"]?.text == "全部替换")
    }

    @Test("a desktop snapshot answer uses text and borrows the outer session id")
    func desktopSnapshotAnswerDecodes() throws {
        let snapshot = try decode(
            SessionNarrativeSnapshot.self,
            #"{"sessionId":"sess-rust","revision":4,"segments":[{"segmentId":"seg","phase":"running","focus":"正在写回复","startedAt":10}],"activeAnswer":{"segmentId":"seg","turn":4,"text":"修好了","final":false}}"#,
        )
        let answer = try #require(snapshot.activeAnswer)
        #expect(answer.sessionId == "sess-rust")
        #expect(answer.segmentId == "seg")
        #expect(answer.turn == 4)
        #expect(answer.delta == "修好了")
        #expect(answer.full == true)
        #expect(answer.final == false)
        #expect(snapshot.segments.count == 1)
    }

    @Test("dance B keeps a short batch in its original order and sinks running rows")
    func danceBKeepsBatchOrder() {
        // `c` finishes before `b`, inside the same short window, and they overlapped.
        // The drawer must not jump `c` above `b`: the batch keeps input order.
        let a = row("a", status: .done, started: 100, ended: 1_000)
        let b = row("b", status: .done, started: 2_000, ended: 2_300)
        let c = row("c", status: .done, started: 2_100, ended: 2_200)
        let newer = row("newer", status: .running, started: 4_000, ended: nil, target: "newer.swift")
        let older = row("older", status: .running, started: 2_500, ended: nil, target: "older.swift")

        let flow = NarrativeFlow.partition([a, b, c, newer, older])

        #expect(flow.completedFlow.map(\.id) == ["a", "b", "c"])
        #expect(flow.activeCluster.map(\.id) == ["older", "newer"])
        #expect(flow.all.map(\.id) == ["a", "b", "c", "older", "newer"])
    }

    @Test("same-target reads collapse, and remote, subagent, and delegated rows do not")
    func coalesceGroupsOnlyTrivialLocalRows() {
        let delegated = DelegationTarget(
            delegationId: "d1",
            route: "local",
            targetHostId: nil,
            targetHostName: "这台手机",
            targetEngine: "local",
            targetSessionId: "child",
            archived: false,
        )
        let merged = NarrativeFlow.coalesce([
            row("1", status: .done, started: 1, ended: 2),
            row("2", status: .done, started: 3, ended: 4),
            row("3", status: .done, started: 5, ended: 6, kind: .remote),
            row("4", status: .done, started: 7, ended: 8, kind: .subagent),
            row("5", status: .done, started: 9, ended: 10, delegation: delegated),
        ])

        #expect(merged.map(\.kind) == [.group, .remote, .subagent, .read])
        #expect(merged[0].id == "group:1+2")
        #expect(merged[0].children.map(\.id) == ["1", "2"])
        #expect(merged[0].presentText == "正在多处查阅 AppModel.swift（2 处）")
        #expect(merged[0].pastText == "已查阅 AppModel.swift（2 处）")
    }

    @Test("an older revision is ignored, and the same segment wakes in place")
    func revisionAndWake() {
        var store = NarrativeStore(sessionId: "s")
        let done = segment("same", phase: .completed, anchor: 10, items: [row("1", status: .done, started: 1, ended: 2)])
        store.apply(.update(NarrativeUpdateEvent(sessionId: "s", revision: 2, segment: done)))
        let live = segment("same", phase: .running, anchor: 10, items: [row("2", status: .running, started: 9, ended: nil)])
        store.apply(.update(NarrativeUpdateEvent(sessionId: "s", revision: 3, segment: live)))

        #expect(store.state.segments.count == 1)
        #expect(store.state.segments[0].isLive)
        #expect(store.state.segments[0].items.map(\.id) == ["2"])

        store.apply(.update(NarrativeUpdateEvent(sessionId: "s", revision: 1, segment: done)))
        #expect(store.state.revision == 3)
        #expect(store.state.segments[0].isLive)
        #expect(store.state.segments[0].items.map(\.id) == ["2"])
    }

    @Test("steer splits one turn by anchor, and an unanchored segment stays on the open tail")
    func steerSplitsByAnchor() {
        let early = segment("early", phase: .completed, turn: 4, anchor: 10)
        let late = segment("late", phase: .running, turn: 4, anchor: 40)
        let open = segment("open", phase: .starting, turn: 4, anchor: nil)
        let all = [late, open, early]

        #expect(NarrativeFlow.segments(anchorSeq: 10, nextAnchorSeq: 40, in: all).map(\.segmentId) == ["early"])
        #expect(NarrativeFlow.segments(anchorSeq: 40, nextAnchorSeq: nil, in: all).map(\.segmentId) == ["late", "open"])
        #expect(NarrativeFlow.segments(anchorSeq: nil, nextAnchorSeq: nil, in: all).isEmpty)

        let ordered = NarrativeState(sessionId: "s", segments: all).orderedSegments
        #expect(ordered.map(\.segmentId) == ["early", "late", "open"])
    }

    @Test("narratives and provenance survive the on-disk cache, and an old file still opens")
    func cacheRoundTrip() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-narrative-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let provenance = DelegationProvenance(
            delegationId: "d1",
            route: "local",
            callerHostId: "h",
            callerHostName: "phone",
            callerEngine: "local",
            callerSessionId: "parent",
            callerTitle: nil,
            promptPreview: nil,
        )
        let delegated = DelegationTarget(
            delegationId: "d1",
            route: "local",
            targetHostId: nil,
            targetHostName: "这台手机",
            targetEngine: "local",
            targetSessionId: "child",
            archived: false,
        )
        let segments = [
            segment(
                "seg",
                phase: .completed,
                anchor: nil,
                items: [row("1", status: .done, started: 1, ended: 2, delegation: delegated)],
            ),
        ]
        let saved = CachedConversation(
            sessionId: "session-1",
            items: [],
            throughSeq: 4,
            narratives: segments,
            provenance: provenance,
        )
        let cache = FileConversationCache(directory: directory)
        await cache.save(saved)
        let loaded = try #require(await FileConversationCache(directory: directory).load(sessionId: "session-1"))
        #expect(loaded.narratives == segments)
        #expect(loaded.provenance == provenance)
        #expect(loaded.narratives?.first?.turn == nil)
        #expect(loaded.narratives?.first?.anchorSeq == nil)
        #expect(loaded.narratives?.first?.items.first?.delegation?.targetHostId == nil)
        #expect(loaded.provenance?.callerTitle == nil)
        #expect(loaded.provenance?.promptPreview == nil)

        let kept = saved.replacingNarrative(segments: nil, provenance: nil)
        #expect(kept.narratives == segments)
        #expect(kept.provenance == provenance)
        let replaced = saved.replacingNarrative(segments: [], provenance: nil)
        #expect(replaced.narratives == [])
        #expect(replaced.provenance == provenance)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = #"{"sessionId":"legacy","items":[],"throughSeq":null,"syncedAt":0,"hasMore":false}"#
        try legacy.write(to: directory.appendingPathComponent("legacy.json"), atomically: true, encoding: .utf8)
        let old = try #require(await FileConversationCache(directory: directory).load(sessionId: "legacy"))
        #expect(old.narratives == nil)
        #expect(old.provenance == nil)
    }

    @Test("a truncated narrative answer is a prefix of the longer history, and equal or unrelated text is not")
    func truncatedNarrativePrefix() {
        let history = "截至 **22:53 CST**：完整425字回复..."
        #expect(NarrativeFlow.isTruncatedPrefix("截至 **22:53", of: history) == true)
        #expect(NarrativeFlow.isTruncatedPrefix("  截至 **22:53\n", of: history) == true)
        #expect(NarrativeFlow.isTruncatedPrefix(history, of: history) == false)
        #expect(NarrativeFlow.isTruncatedPrefix("完全不同的回复", of: history) == false)
        #expect(NarrativeFlow.isTruncatedPrefix("   ", of: history) == false)
        #expect(NarrativeFlow.isTruncatedPrefix("截至 **22:53", of: " \n") == false)
    }

    @Test("an old unanchored segment does not claim turn 45, and a live local pending row does")
    func unanchoredClaimRejectsHistoricalTurns() {
        let turnStarted = Date(timeIntervalSince1970: 1_700_000_000)
        let turn6 = TurnNarrativeSegment(
            segmentId: "turn-6-seg-2",
            turn: 6,
            anchorSeq: nil,
            phase: .interrupted,
            focus: "已先处理 2 项",
            startedAt: milliseconds(turnStarted.addingTimeInterval(-3 * 3600)),
        )
        let turn8 = TurnNarrativeSegment(
            segmentId: "turn-8-seg-1",
            turn: 8,
            anchorSeq: nil,
            phase: .interrupted,
            focus: "已先处理 56 项",
            startedAt: milliseconds(turnStarted.addingTimeInterval(-10 * 3600)),
        )
        let pending = TurnNarrativeSegment(
            segmentId: "local-pending-0000001700000005000",
            phase: .starting,
            focus: "Understanding your request…",
            startedAt: milliseconds(turnStarted.addingTimeInterval(5)),
        )
        let ancientUntagged = TurnNarrativeSegment(
            segmentId: "turn-old-seg-0",
            phase: .interrupted,
            focus: "已先处理 56 项",
            startedAt: milliseconds(turnStarted.addingTimeInterval(-10 * 3600)),
        )
        #expect(NarrativeFlow.claimsUnanchored(turn6, forTurn: 45, turnStartedAt: turnStarted) == false)
        #expect(NarrativeFlow.claimsUnanchored(turn8, forTurn: 45, turnStartedAt: turnStarted) == false)
        #expect(NarrativeFlow.claimsUnanchored(pending, forTurn: 45, turnStartedAt: turnStarted) == true)
        #expect(NarrativeFlow.claimsUnanchored(ancientUntagged, forTurn: 45, turnStartedAt: turnStarted) == false)
    }

    @Test("a zombie running segment does not keep the session live after turn 45 has ended")
    func zombieRunningSegmentIsNotSessionLive() {
        let ended = Date(timeIntervalSince1970: 1_700_000_000)
        let latest = ConversationTurn(
            turn: 45,
            prompts: [],
            steps: [],
            startedAt: ended.addingTimeInterval(-30),
            endedAt: ended,
            endedReason: "completed",
            firstSeq: 900,
            endSeq: 950,
        )
        let zombie = TurnNarrativeSegment(
            segmentId: "turn-9-seg-0",
            turn: 9,
            anchorSeq: 100,
            phase: .running,
            focus: "仍在跑",
            startedAt: milliseconds(ended.addingTimeInterval(-10 * 3600)),
        )
        let completed = TurnNarrativeSegment(
            segmentId: "turn-45-seg-0",
            turn: 45,
            anchorSeq: 900,
            phase: .completed,
            focus: "已完成",
            summary: "完成",
            startedAt: milliseconds(ended.addingTimeInterval(-20)),
            endedAt: milliseconds(ended),
        )
        let sessionId = "ses_d67391b83ffddal2IkO4E8AvG9"
        let stale = NarrativeState(sessionId: sessionId, segments: [zombie, completed])
        #expect(NarrativeFlow.isSessionLive(stale, latestTurn: latest, sessionRunning: false) == false)

        let running = TurnNarrativeSegment(
            segmentId: "turn-45-seg-0",
            turn: 45,
            anchorSeq: 900,
            phase: .running,
            focus: "正在写回复",
            startedAt: milliseconds(ended.addingTimeInterval(-5)),
        )
        let liveTurn = NarrativeState(sessionId: sessionId, segments: [zombie, running])
        #expect(NarrativeFlow.isSessionLive(liveTurn, latestTurn: latest, sessionRunning: false) == true)

        let pending = TurnNarrativeSegment(
            segmentId: "local-pending-0000001700000002000",
            phase: .starting,
            focus: "Understanding your request…",
            startedAt: milliseconds(ended.addingTimeInterval(2)),
        )
        let justSent = NarrativeState(sessionId: sessionId, segments: [zombie, completed, pending])
        #expect(NarrativeFlow.isSessionLive(justSent, latestTurn: latest, sessionRunning: false) == true)
    }

    private func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func jsonValue(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func row(
        _ id: String,
        status: NarrativeActionStatus,
        started: Int64,
        ended: Int64?,
        target: String = "AppModel.swift",
        kind: NarrativeActionKind = .read,
        delegation: DelegationTarget? = nil,
    ) -> NarrativeAction {
        NarrativeAction(
            id: id,
            kind: kind,
            status: status,
            presentText: "正在分析 \(target)",
            pastText: "已分析 \(target)",
            target: target,
            fileExt: "swift",
            startedAt: started,
            endedAt: ended,
            delegation: delegation,
        )
    }

    private func segment(
        _ id: String,
        phase: NarrativePhase,
        turn: Int? = nil,
        anchor: Int?,
        items: [NarrativeAction] = [],
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            turn: turn,
            anchorSeq: anchor,
            phase: phase,
            focus: "正在查阅源代码",
            startedAt: 1,
            items: items,
        )
    }
}
