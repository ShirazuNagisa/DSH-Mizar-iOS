//
//  OpenCodeSeqTests.swift
//  MizarKitTests
//
//  OpenCode seq is epoch_ms * 1_000_000 + rank. That sits near 1.8e18, past
//  2^53, so a Double cannot tell two records in the same millisecond apart.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("OpenCode 64-bit seq")
struct OpenCodeSeqTests {
    /// The integer the host sends, and the two values `Double` turns the
    /// neighbouring TurnStart / UserMessage pair into.
    private static let exactSeq: Int64 = 1_798_025_100_803_000_001
    private static let turn3Start = 1_798_016_797_914_000_000
    private static let turn3User = 1_798_016_797_914_000_001
    private static let turn3StartRounded = 1_798_016_797_913_999_872
    private static let turn3UserRounded = 1_798_016_797_914_000_128
    private static let turn4Start = 1_798_016_797_803_000_000
    private static let turn4User = 1_798_016_797_803_000_001
    private static let turn4Rounded = 1_798_016_797_803_000_064

    @Test("an integer above 2^53 decodes and encodes as Int64, and 1.5 and true do not")
    func integerRoundTrip() throws {
        let decoded = try jsonValue(
            #"{"seq":1798025100803000001,"ok":true,"half":1.5,"n":42,"items":[1798025100803000001]}"#,
        )
        guard case .integer(let seq) = decoded["seq"] else {
            Issue.record("large seq decoded as \(String(describing: decoded["seq"]))")
            return
        }
        #expect(seq == Self.exactSeq)
        #expect(decoded["seq"]?.intValue == Int(Self.exactSeq))

        guard case .bool(true) = decoded["ok"] else {
            Issue.record("true decoded as \(String(describing: decoded["ok"]))")
            return
        }
        guard case .number(let half) = decoded["half"] else {
            Issue.record("1.5 decoded as \(String(describing: decoded["half"]))")
            return
        }
        #expect(half == 1.5)
        #expect(decoded["half"]?.intValue == nil)

        #expect(decoded["n"] == JSONValue.integer(42))
        #expect(decoded["n"] == JSONValue.number(42))
        #expect(JSONValue.number(42) == JSONValue.integer(42))
        let rounded = Double(Self.exactSeq)
        #expect(JSONValue.integer(Self.exactSeq) != JSONValue.number(rounded))
        if case .array(let items) = decoded["items"] {
            #expect(items.first != JSONValue.number(rounded))
        } else {
            Issue.record("items did not decode as an array")
        }

        let encoded = try JSONEncoder().encode(decoded["seq"])
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text.contains(String(Self.exactSeq)))
        let roundTrip = try JSONDecoder().decode(JSONValue.self, from: encoded)
        #expect(roundTrip == JSONValue.integer(Self.exactSeq))
        #expect(JSONValue.number(3).intValue == 3)
        #expect(JSONValue.number(3.5).intValue == nil)
        #expect(JSONValue.integer(7).numberValue == 7)
    }

    @Test("two OpenCode records in one millisecond keep distinct seq ids")
    func recordIdsDoNotCollide() throws {
        let records = try JSONDecoder().decode(
            [SessionRecord].self,
            from: Data(
                #"[{"type":"event","seq":1798016797914000000,"time":1},{"type":"event","seq":1798016797914000001,"time":1}]"#
                    .utf8,
            ),
        )
        #expect(records.map(\.seq) == [Self.turn3Start, Self.turn3User])
        #expect(records.map(\.recordId) == [
            "seq-\(Self.turn3Start)",
            "seq-\(Self.turn3User)",
        ])
        #expect(Set(records.map(\.recordId)).count == 2)
        // The same two numbers through Double land on different magnitudes and
        // would have shared or swapped identities.
        #expect(Int(exactly: Double(Self.turn3Start)) == Self.turn3StartRounded)
        #expect(Int(exactly: Double(Self.turn3User)) == Self.turn3UserRounded)
        #expect(Int(exactly: Double(Self.turn4Start)) == Self.turn4Rounded)
        #expect(Int(exactly: Double(Self.turn4User)) == Self.turn4Rounded)
    }

    @Test("afterSeq and session.activity send the exact integer")
    func cursorAndActivityEncodeTheInteger() async throws {
        let cursor = SessionMessagesCursor.after(Int(Self.exactSeq))
        let field = try #require(cursor.fieldValue)
        let encoded = try JSONEncoder().encode(field)
        #expect(String(decoding: encoded, as: UTF8.self).contains(String(Self.exactSeq)))
        #expect(try JSONDecoder().decode(JSONValue.self, from: encoded) == .integer(Self.exactSeq))

        let answer = #"{"sessionId":"s-1"}"#
        let transport = StubTransport { text in
            guard let type = frameType(of: text) else { return [] }
            if type == "hello" { return [welcomeFrame()] }
            if type == "session.activity" {
                let result = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8))
                return [okFrame(id: correlationId(of: text) ?? "", result: result)]
            }
            return []
        }
        let connection = MizarConnection(
            configuration: .init(authority: "127.0.0.1:19390", token: "mz_test"),
            makeTransport: { transport },
        )
        _ = try await connection.connect()
        _ = try await connection.sessionActivity(
            sessionId: "s-1",
            maxEntries: 20,
            beforeSeq: Int(Self.exactSeq),
            turn: 4,
        )
        let request = try #require(await transport.sent.last)
        #expect(request.contains(String(Self.exactSeq)))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(request.utf8))
        let payload = try #require(decoded["payload"])
        #expect(payload["beforeSeq"] == .integer(Self.exactSeq))
        #expect(payload["maxEntries"] == .integer(20))
        #expect(payload["turn"] == .integer(4))
    }

    @Test("a narrative update keeps the exact anchorSeq")
    func narrativeAnchorStaysExact() throws {
        let data = try jsonValue(
            #"{"sessionId":"s","revision":1,"segment":{"segmentId":"seg","phase":"running","focus":"查阅","startedAt":1,"turn":3,"anchorSeq":1798016797914000001}}"#,
        )
        guard case .update(let update) = NarrativeReducer.decode(name: "narrative.update", data: data) else {
            Issue.record("narrative.update did not decode")
            return
        }
        #expect(update.segment.anchorSeq == Self.turn3User)
        #expect(update.segment.turn == 3)
    }

    @Test("a cache written through Double asks for one full page, then stops")
    func precisionRepairCursor() throws {
        let broken = try JSONDecoder().decode(
            CachedConversation.self,
            from: Data(
                #"{"sessionId":"s","items":[],"syncedAt":0,"hasMore":false,"deliveredSeq":1798016797914000128}"#
                    .utf8,
            ),
        )
        #expect(broken.seqPrecisionFixed == nil)
        #expect(broken.needsSeqPrecisionRepair)
        #expect(SessionMessagesCursor.resolving(broken) == .empty)

        let marked = CachedConversation(
            sessionId: "s",
            items: [],
            throughSeq: nil,
            hasMore: false,
            deliveredSeq: Self.turn3UserRounded,
            seqPrecisionFixed: true,
        )
        #expect(!marked.needsSeqPrecisionRepair)
        #expect(SessionMessagesCursor.resolving(marked) == .after(Self.turn3UserRounded))

        let limit = CachedConversation.seqPrecisionLimit
        let onTheLine = CachedConversation(
            sessionId: "s",
            items: [],
            throughSeq: nil,
            hasMore: false,
            deliveredSeq: limit,
        )
        #expect(!onTheLine.needsSeqPrecisionRepair)
        #expect(SessionMessagesCursor.resolving(onTheLine) == .after(limit))

        let justOver = CachedConversation(
            sessionId: "s",
            items: [],
            throughSeq: nil,
            hasMore: false,
            deliveredSeq: limit + 1,
        )
        #expect(justOver.needsSeqPrecisionRepair)
        #expect(SessionMessagesCursor.resolving(justOver) == .empty)

        let small = CachedConversation(
            sessionId: "s",
            items: [],
            throughSeq: nil,
            hasMore: false,
            deliveredSeq: 42,
        )
        #expect(!small.needsSeqPrecisionRepair)
        #expect(SessionMessagesCursor.resolving(small) == .after(42))
        #expect(SessionMessagesCursor.resolving(nil) == .empty)

        let unstated = CachedConversation(sessionId: "s", items: [], throughSeq: nil, hasMore: false)
        #expect(SessionMessagesCursor.resolving(unstated) == .unstated)

        let preserved = broken.replacingTurns(nil)
        #expect(preserved.seqPrecisionFixed == nil)
        #expect(preserved.needsSeqPrecisionRepair)
    }

    @Test("Turn 3 keeps the process row under the prompt when the cache seq was rounded")
    func turn3ProcessStaysAboveTheAnswer() {
        let anchor = Self.turn3User
        let segment = segment("proc", turn: 3, anchor: anchor)
        let assistant = Self.turn3User + 10_000
        for order in [Self.turn3Start, Self.turn3StartRounded] {
            for userSeq in [Self.turn3User, Self.turn3UserRounded] {
                let layout = layout(
                    turn: 3,
                    orderSeq: order,
                    items: [
                        item("user", seq: userSeq, role: .user),
                        item("assistant", seq: assistant, role: .assistant),
                    ],
                    segments: [segment],
                    nextAnchorSeq: assistant + 1_000,
                )
                #expect(rowLabels(layout) == ["item:user", "narrative:proc", "item:assistant"])
                #expect(processStaysAboveAnswers(layout))
                #expect(layout.ownedSegmentIds == ["proc"])
            }
        }
    }

    @Test("Turn 4 owns its process row, and Turn 3 cannot take it")
    func turn4DoesNotLeakIntoTurn3() {
        let turn4 = segment("turn4", turn: 4, anchor: Self.turn4User)
        let turn3 = segment("turn3", turn: 3, anchor: Self.turn3User)
        let leaked = layout(
            turn: 3,
            orderSeq: Self.turn3StartRounded,
            items: [
                item("user-3", seq: Self.turn3UserRounded, role: .user),
                item("assistant-3", seq: Self.turn3User + 5_000, role: .assistant),
            ],
            segments: [turn3, turn4],
            // Wider than Turn 4's exact anchor, which is what a rounded-up
            // next orderSeq used to do. The turn number still refuses it.
            nextAnchorSeq: nil,
        )
        #expect(leaked.ownedSegmentIds == ["turn3"])
        #expect(rowLabels(leaked) == ["item:user-3", "narrative:turn3", "item:assistant-3"])

        let owned = layout(
            turn: 4,
            orderSeq: Self.turn4Rounded,
            items: [
                item("user-4", seq: Self.turn4Rounded, role: .user),
                item("assistant-4", seq: Self.turn4Rounded + 5_000, role: .assistant),
            ],
            segments: [turn3, turn4],
            nextAnchorSeq: Self.turn4Rounded + 9_000,
        )
        #expect(owned.ownedSegmentIds == ["turn4"])
        #expect(rowLabels(owned) == ["item:user-4", "narrative:turn4", "item:assistant-4"])
        #expect(processStaysAboveAnswers(owned))
    }

    @Test("a same-turn anchor past the next rounded boundary stays under the prompt")
    func leftoverStaysAboveTheAnswer() {
        let segment = segment("late", turn: 5, anchor: 1_060)
        let layout = layout(
            turn: 5,
            orderSeq: 1_000,
            items: [
                item("user", seq: 1_001, role: .user),
                item("assistant", seq: 1_200, role: .assistant),
            ],
            segments: [segment],
            nextAnchorSeq: 1_050,
        )
        #expect(rowLabels(layout) == ["item:user", "narrative:late", "item:assistant"])
        #expect(layout.ownedSegmentIds == ["late"])
    }

    @Test("a steer splits each process row under its own user bubble, above each answer")
    func steerSplitsUnderEachUser() {
        let first = segment("first", turn: 8, anchor: 150)
        let second = segment("second", turn: 8, anchor: 250)
        let layout = layout(
            turn: 8,
            orderSeq: 100,
            items: [
                item("user-1", seq: 100, role: .user),
                item("assistant-1", seq: 180, role: .assistant),
                item("user-2", seq: 200, role: .user),
                item("assistant-2", seq: 280, role: .assistant),
            ],
            segments: [second, first],
            nextAnchorSeq: 400,
        )
        #expect(rowLabels(layout) == [
            "item:user-1",
            "narrative:first",
            "item:assistant-1",
            "item:user-2",
            "narrative:second",
            "item:assistant-2",
        ])
        #expect(processStaysAboveAnswers(layout))
        #expect(layout.ownedSegmentIds == ["first", "second"])
    }

    private func jsonValue(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private func segment(_ id: String, turn: Int?, anchor: Int?) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            turn: turn,
            anchorSeq: anchor,
            phase: .completed,
            focus: "查阅源代码",
            startedAt: 1,
        )
    }

    private func item(
        _ id: String,
        seq: Int?,
        role: NarrativeFlow.NarrativeTurnLayoutItem.Role,
    ) -> NarrativeFlow.NarrativeTurnLayoutItem {
        NarrativeFlow.NarrativeTurnLayoutItem(id: id, seq: seq, role: role)
    }

    private func layout(
        turn: Int?,
        orderSeq: Int?,
        items: [NarrativeFlow.NarrativeTurnLayoutItem],
        segments: [TurnNarrativeSegment],
        nextAnchorSeq: Int?,
    ) -> NarrativeFlow.NarrativeTurnLayout {
        NarrativeFlow.layoutTurn(
            turnNumber: turn,
            orderSeq: orderSeq,
            items: items,
            segments: segments,
            nextAnchorSeq: nextAnchorSeq,
            claimsUnanchoredTail: false,
            turnStartedAt: nil,
            isNoticeOnly: false,
        )
    }

    private func rowLabels(_ layout: NarrativeFlow.NarrativeTurnLayout) -> [String] {
        layout.rows.map { row in
            switch row {
            case .item(let id):
                "item:\(id)"
            case .narrative(_, let ids):
                "narrative:" + ids.joined(separator: "+")
            }
        }
    }

    /// A process row may follow an earlier answer in a steer. It may not follow
    /// the answer of the user bubble it hangs under.
    private func processStaysAboveAnswers(_ layout: NarrativeFlow.NarrativeTurnLayout) -> Bool {
        var assistantSinceUser = false
        for row in layout.rows {
            switch row {
            case .item(let id) where id.hasPrefix("user"):
                assistantSinceUser = false
            case .item(let id) where id.hasPrefix("assistant"):
                assistantSinceUser = true
            case .narrative where assistantSinceUser:
                return false
            default:
                break
            }
        }
        return true
    }
}
