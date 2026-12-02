//
//  SessionInfoCenterTests.swift
//  DSH-MizarTests
//
//  The drawer's projection has exactly one writer, and this is what keeps it
//  honest: a read that started before the operator left a conversation is not
//  allowed to publish into the one they are looking at now, even when the two
//  conversations have the same id on different computers -- or the same computer
//  twice, in the A -> B -> A case a generation-only guard gets wrong.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
struct SessionInfoCenterTests {
    private func identity(_ session: String = "s1", host: String = "h1") -> SessionInfoIdentity {
        SessionInfoIdentity(hostId: host, sessionId: session)
    }

    private func frame(title: String? = nil, tokens: Int? = nil) -> SessionStatsFrame {
        SessionStatsFrame(
            tokenUsage: tokens.map {
                TokenUsage(
                    uncachedInputTokens: $0,
                    outputTokens: 0,
                    cacheReadTokens: 0,
                    cacheWriteTokens: 0,
                    billedInputTokens: $0,
                )
            },
            title: title,
        )
    }

    @Test func aFramePublishesForTheConversationItWasReadFor() {
        let centre = SessionInfoCenter()
        let ticket = centre.focus(identity())
        #expect(centre.publish(frame(title: "Mine"), for: ticket))
        #expect(centre.frame?.title == "Mine")
        #expect(centre.lastReadAt != nil)
    }

    @Test func aReadFromTheConversationBeingLeftIsRefused() {
        let centre = SessionInfoCenter()
        let stale = centre.focus(identity("a"))
        centre.focus(identity("b"))
        #expect(centre.publish(frame(title: "A's"), for: stale) == false)
        #expect(centre.frame == nil)
    }

    @Test func comingBackToTheSameConversationDoesNotReviveAnOlderRead() {
        let centre = SessionInfoCenter()
        let first = centre.focus(identity("a"))
        centre.focus(identity("b"))
        centre.focus(identity("a"))
        // Same identity, older epoch: the answer was measured against a screen
        // that no longer exists, and it may be older than what is there now.
        #expect(centre.publish(frame(title: "stale"), for: first) == false)
        #expect(centre.frame == nil)
    }

    @Test func aFailureKeepsWhatIsAlreadyKnown() {
        let centre = SessionInfoCenter()
        let ticket = centre.focus(identity())
        centre.publish(frame(title: "Known"), for: ticket)
        #expect(centre.noteFailure(for: ticket))
        #expect(centre.frame?.title == "Known")
        #expect(centre.lastReadFailed)
    }

    @Test func aThinnerFrameDoesNotEraseTheKnownFields() {
        let centre = SessionInfoCenter()
        let ticket = centre.focus(identity())
        centre.publish(SessionStatsFrame(
            context: ContextPressure(
                window: 1_000,
                pressureTokens: 100,
                projectedTokens: nil,
                percent: nil,
                breakdown: nil,
            ),
            title: "Known",
        ), for: ticket)
        // The host's second answer carries no title and no context: a cold
        // session. It must not take the known figures off the card.
        #expect(centre.publish(SessionStatsFrame(), for: ticket))
        #expect(centre.frame?.title == "Known")
        #expect(centre.frame?.context?.window == 1_000)
    }

    @Test func aSnapshotForAnotherComputerIsRefused() {
        let centre = SessionInfoCenter()
        centre.focus(identity(host: "h1"))
        #expect(centre.snapshot(
            hostId: "h2",
            row: nil,
            workspaceTitle: nil,
            knownTitle: nil,
            chosenModel: nil,
            awaitingApproval: false,
            lastTurn: nil,
            offline: false,
        ) == nil)
    }

    @Test func theSnapshotUsesTheRowsFallbacksWhenTheFrameHasNothing() {
        let centre = SessionInfoCenter()
        centre.focus(identity())
        let row = SessionRow(
            sessionId: "s1",
            updatedAt: 0,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: "/Users/x/Project",
            title: "Row title",
            model: "row-model",
            context: ContextPressure(
                window: 2_000,
                pressureTokens: 500,
                projectedTokens: nil,
                percent: nil,
                breakdown: nil,
            ),
        )
        let snapshot = centre.snapshot(
            hostId: "h1",
            row: row,
            workspaceTitle: nil,
            knownTitle: nil,
            chosenModel: nil,
            awaitingApproval: false,
            lastTurn: nil,
            offline: true,
        )
        #expect(snapshot?.workspace == "Project")
        #expect(snapshot?.sessionTitle == "Row title")
        #expect(snapshot?.model == "row-model")
        #expect(snapshot?.occupancy.percent == 25)
        #expect(snapshot?.status == .idle)
        #expect(snapshot?.offline == true)
    }

    @Test func anApprovalForThisSessionOutranksWhatTheRowSays() {
        let centre = SessionInfoCenter()
        centre.focus(identity())
        let row = SessionRow(
            sessionId: "s1",
            updatedAt: 0,
            running: true,
            blank: false,
            agentAvailable: true,
            cwd: nil,
        )
        let snapshot = centre.snapshot(
            hostId: "h1",
            row: row,
            workspaceTitle: nil,
            knownTitle: nil,
            chosenModel: nil,
            awaitingApproval: true,
            lastTurn: nil,
            offline: false,
        )
        #expect(snapshot?.status == .awaitingApproval)
    }

    @Test func anEmptySessionIsNeverAKey() {
        let centre = SessionInfoCenter()
        let ticket = centre.focus(SessionInfoIdentity(hostId: "h1", sessionId: ""))
        #expect(centre.identity == nil)
        #expect(centre.publish(frame(title: "x"), for: ticket) == false)
    }
}
