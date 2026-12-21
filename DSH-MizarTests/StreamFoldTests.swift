//
//  StreamFoldTests.swift
//  DSH-MizarTests
//
//  How a narrative segment is kept: an update replaces its row, an answer
//  grows or replaces the text, a snapshot replaces the list, and a dropped
//  link marks the live row interrupted. The view folds the drawer once the
//  formal answer starts.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@Suite("Narrative fold")
struct StreamFoldTests {
    private func segment(
        _ id: String,
        phase: NarrativePhase = .running,
        focus: String = "Reading the session",
        anchor: Int? = nil,
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            anchorSeq: anchor,
            phase: phase,
            focus: focus,
            startedAt: 1_700_000_000_000,
        )
    }

    private func update(
        _ segment: TurnNarrativeSegment,
        revision: Int,
        provenance: DelegationProvenance? = nil,
    ) -> NarrativeEvent {
        .update(NarrativeUpdateEvent(
            sessionId: "session",
            revision: revision,
            segment: segment,
            provenance: provenance,
        ))
    }

    @Test("an update replaces the segment with the same id")
    func updateReplacesSegment() {
        var store = NarrativeStore(sessionId: "session")
        store.apply(update(segment("a", focus: "First"), revision: 1))
        store.apply(update(segment("a", phase: .completed, focus: "Done"), revision: 2))
        #expect(store.state.segments.count == 1)
        #expect(store.state.segments[0].focus == "Done")
        #expect(store.state.segments[0].phase == .completed)
        #expect(store.state.revision == 2)
    }

    @Test("an answer appends until a full frame replaces it")
    func answerAppendsThenReplaces() {
        var state = NarrativeState(sessionId: "session")
        state = NarrativeReducer.reduce(state, .answer(NarrativeAnswerEvent(
            sessionId: "session",
            segmentId: "a",
            delta: "Hello",
            full: false,
            final: false,
        )))
        state = NarrativeReducer.reduce(state, .answer(NarrativeAnswerEvent(
            sessionId: "session",
            segmentId: "a",
            delta: " there",
            full: false,
            final: false,
        )))
        #expect(state.answers["a"]?.text == "Hello there")
        #expect(state.answers["a"]?.final == false)

        state = NarrativeReducer.reduce(state, .answer(NarrativeAnswerEvent(
            sessionId: "session",
            segmentId: "a",
            delta: "Replaced",
            full: true,
            final: true,
        )))
        #expect(state.answers["a"]?.text == "Replaced")
        #expect(state.answers["a"]?.final == true)
    }

    @Test("a snapshot replaces the segment list and keeps a newer provenance")
    func snapshotReplacesSegments() {
        let provenance = DelegationProvenance(
            delegationId: "dep",
            route: "lan",
            callerHostId: "mac",
            callerHostName: "Mac Studio",
            callerEngine: "codex",
            callerSessionId: "codex:caller",
        )
        var state = NarrativeReducer.reduce(
            NarrativeState(sessionId: "session"),
            update(segment("old"), revision: 1, provenance: provenance),
        )
        state = NarrativeReducer.reduce(state, .snapshot(SessionNarrativeSnapshot(
            sessionId: "session",
            revision: 4,
            segments: [segment("new", phase: .completed)],
        )))
        #expect(state.segments.map(\.segmentId) == ["new"])
        #expect(state.provenance == provenance)
        #expect(state.revision == 4)
    }

    @Test("provenance sticks when a later update omits it")
    func provenanceSticks() {
        let provenance = DelegationProvenance(
            delegationId: "dep",
            route: "local",
            callerHostId: "local-kernel",
            callerHostName: "",
            callerEngine: "codex",
            callerSessionId: "codex:caller",
        )
        var state = NarrativeReducer.reduce(
            NarrativeState(sessionId: "session"),
            update(segment("a"), revision: 1, provenance: provenance),
        )
        state = NarrativeReducer.reduce(state, update(segment("a", focus: "Still"), revision: 2))
        #expect(state.provenance == provenance)
    }

    @Test("a lower revision is ignored")
    func lowerRevisionIsIgnored() {
        var state = NarrativeReducer.reduce(
            NarrativeState(sessionId: "session"),
            update(segment("a", focus: "Current"), revision: 5),
        )
        state = NarrativeReducer.reduce(
            state,
            update(segment("b", focus: "Stale"), revision: 4),
        )
        #expect(state.revision == 5)
        #expect(state.segments.map(\.segmentId) == ["a"])
        #expect(state.segments[0].focus == "Current")
    }

    @Test("a dropped link marks only the live row interrupted")
    func linkInterrupt() {
        var store = NarrativeStore(sessionId: "session")
        store.apply(update(segment("live"), revision: 1))
        store.apply(update(segment("done", phase: .completed, focus: "Finished"), revision: 2))
        store.markLinkInterrupted(focus: "The connection dropped")
        let live = store.state.segments.first { $0.segmentId == "live" }
        let done = store.state.segments.first { $0.segmentId == "done" }
        #expect(live?.phase == .interrupted)
        #expect(live?.focus == "The connection dropped")
        #expect(done?.phase == .completed)
        #expect(done?.focus == "Finished")
    }

    @Test("the process row folds when the answer streams, and the answer is not typed")
    func viewFoldsTheDrawerAndDoesNotType() throws {
        let process = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/NarrativeProcessView.swift",
        )
        #expect(process.contains("onChange(of: answerStreaming)"))
        #expect(process.contains("expanded = false"))
        #expect(process.contains(#"String(localized: "Archived")"#))
        #expect(process.contains("colorScheme"))
        #expect(process.contains(#"pattern: "(?<=\\s|^)[+-]\\d+""#))

        let answer = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/StreamingAnswerView.swift",
        )
        #expect(answer.contains("MarkdownMessage("))
        #expect(answer.contains(".textSelection(.enabled)"))
        #expect(!answer.contains("Typewriter"))
        #expect(!answer.contains("Task.sleep"))
    }
}
