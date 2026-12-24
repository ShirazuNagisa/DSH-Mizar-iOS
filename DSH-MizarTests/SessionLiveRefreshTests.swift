//
//  SessionLiveRefreshTests.swift
//  DSH-MizarTests
//
//  A desktop session.changed used to refresh only the sidebar, and a second
//  event inside the two-second cooldown was dropped. The open conversation
//  now hears the push immediately, and the catalog refresh is retried once.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Live session refresh", .serialized)
struct SessionLiveRefreshTests {
    @Test("a session.changed during the cooldown is kept and run once")
    func cooldownDoesNotDropTheNextChange() async throws {
        let model = AppModel(conversations: InMemoryConversationCache())
        model.setAppActive(true)
        model.sessionChangedCoalesceDelay = .milliseconds(20)
        model.sessionChangedCooldown = .milliseconds(20)

        await model.handleSessionChanged(.object([
            "sessionId": .string("desktop"),
            "running": .bool(true),
        ]))
        #expect(model.sessionLiveRefreshVersion["desktop"] == 1)
        #expect(model.sessionChangedPending == false)

        await model.handleSessionChanged(.object([
            "sessionId": .string("desktop"),
            "running": .bool(false),
        ]))
        #expect(model.sessionChangedPending == true)
        #expect(model.sessionLiveRefreshVersion["desktop"] == 2)

        await model.waitForSessionChangedRefresh()
        #expect(model.sessionChangedPending == false)
        #expect(model.sessionChangedRefreshCount == 2)
        #expect(model.sessionLiveRefreshVersion["desktop"] == 2)
        model.setAppActive(false)
    }

    @Test("removing a session does not ask the open conversation to reload")
    func removedSessionDoesNotBump() async {
        let model = AppModel(conversations: InMemoryConversationCache())
        model.setAppActive(true)
        await model.handleSessionChanged(.object([
            "sessionId": .string("desktop"),
            "removed": .bool(true),
        ]))
        #expect(model.sessionLiveRefreshVersion["desktop"] == nil)
        model.setAppActive(false)
    }

    @Test("a new segment, a settle, and a final answer each pull the open conversation")
    func narrativeEventsBumpTheOpenConversation() {
        let model = AppModel(conversations: InMemoryConversationCache())
        let session = "desktop"

        model.absorbNarrative(.update(update(session, revision: 1, segment: segment("live", phase: .running))))
        #expect(model.sessionLiveRefreshVersion[session] == 1)

        // Still live: a focus change is not a new turn and not a settle.
        model.absorbNarrative(.update(update(
            session,
            revision: 2,
            segment: segment("live", phase: .running, focus: "仍在写"),
        )))
        #expect(model.sessionLiveRefreshVersion[session] == 1)

        model.absorbNarrative(.update(update(session, revision: 3, segment: segment("live", phase: .completed))))
        #expect(model.sessionLiveRefreshVersion[session] == 2)

        model.absorbNarrative(.answer(answer(session, segmentId: "live", final: false)))
        #expect(model.sessionLiveRefreshVersion[session] == 2)

        model.absorbNarrative(.answer(answer(session, segmentId: "live", final: true)))
        #expect(model.sessionLiveRefreshVersion[session] == 3)

        // A revision the reducer rejects does not count as a new segment.
        model.absorbNarrative(.update(update(session, revision: 1, segment: segment("stale", phase: .running))))
        #expect(model.sessionLiveRefreshVersion[session] == 3)

        model.absorbNarrative(.snapshot(SessionNarrativeSnapshot(
            sessionId: session,
            revision: 4,
            segments: [segment("snap", phase: .running)],
        )))
        #expect(model.sessionLiveRefreshVersion[session] == 3)

        model.absorbNarrative(.update(update(session, revision: 5, segment: segment("settled-new", phase: .completed))))
        #expect(model.sessionLiveRefreshVersion[session] == 4)
    }

    private func segment(
        _ id: String,
        phase: NarrativePhase,
        focus: String = "查阅源代码",
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            turn: 1,
            anchorSeq: 10,
            phase: phase,
            focus: focus,
            startedAt: 1,
        )
    }

    private func update(
        _ sessionId: String,
        revision: Int,
        segment: TurnNarrativeSegment,
    ) -> NarrativeUpdateEvent {
        NarrativeUpdateEvent(sessionId: sessionId, revision: revision, segment: segment)
    }

    private func answer(_ sessionId: String, segmentId: String, final: Bool) -> NarrativeAnswerEvent {
        NarrativeAnswerEvent(
            sessionId: sessionId,
            segmentId: segmentId,
            turn: 1,
            delta: "正文",
            full: false,
            final: final,
        )
    }
}
