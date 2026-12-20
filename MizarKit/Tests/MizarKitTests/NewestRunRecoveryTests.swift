//
//  NewestRunRecoveryTests.swift
//  MizarKitTests
//
//  A newest turn has no later turn to prove it ended. The host's session list
//  does: when the host says the session stopped, a cached newest turn that
//  still counts must not stay running for ever.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Newest run fallback")
struct NewestRunRecoveryTests {
    private func date(_ seconds: Double) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func prompt(_ seq: Int, at: Double? = nil) -> ConversationItem {
        .message(
            id: "seq-\(seq)",
            role: .user,
            text: "prompt \(seq)",
            at: date(at ?? Double(seq)),
        )
    }

    private func step(_ seq: Int, at: Double? = nil) -> ConversationItem {
        .message(
            id: "seq-\(seq)",
            role: .assistant,
            text: "step \(seq)",
            at: date(at ?? Double(seq)),
        )
    }

    private func turn(
        _ number: Int?,
        prompts: [Int] = [],
        steps: [Int] = [],
        stepCount: Int? = nil,
        startedAt: Double? = nil,
        endedAt: Double? = nil,
        ended: String? = nil,
        firstSeq: Int? = nil,
        lastTurn: Int? = nil,
        endSeq: Int? = nil,
        tokens: Int? = nil,
    ) -> ConversationTurn {
        ConversationTurn(
            turn: number,
            prompts: prompts.map { prompt($0) },
            steps: steps.map { step($0) },
            stepCount: stepCount,
            startedAt: startedAt.map(date),
            endedAt: endedAt.map(date),
            endedReason: ended,
            firstSeq: firstSeq,
            lastTurn: lastTurn ?? number,
            endSeq: endSeq,
            tokenUsage: tokens.flatMap { TurnTokenUsage(totalTokens: $0) },
        )
    }

    @Test("a prompt-less turn that is not the next number is not folded into an unrelated turn")
    func nonAdjacentIsNotAContinuation() {
        // The real shape: a page cut inside turn 7 left its prompt and
        // `turn/start` in the previous page, so the cache holds turn 5 and a
        // prompt-less turn 7. Turn 7 is not a continuation of turn 5.
        let five = turn(
            5,
            prompts: [1164],
            steps: [1752],
            startedAt: 100,
            endedAt: 200,
            ended: "completed",
            firstSeq: 1161,
        )
        let seven = turn(
            7,
            steps: [3524],
            startedAt: 400,
            endedAt: 500,
            ended: "completed",
            firstSeq: 3524,
        )

        let merged = mergeTurns(cached: [], fresh: [five, seven])

        #expect(merged.count == 2)
        #expect(merged.map(\.turn) == [5, 7])
        #expect(merged[1].steps.map(\.id) == ["seq-3524"])
        #expect(merged[1].endedAt != nil)
    }

    @Test("a real consecutive continuation is still folded")
    func adjacentContinuationStillFolds() {
        let five = turn(5, prompts: [1164], steps: [1752], ended: "completed")
        let six = turn(6, steps: [2685], ended: "completed")

        let merged = mergeTurns(cached: [], fresh: [five, six])

        #expect(merged.count == 1)
        #expect(merged.first?.lastTurn == 6)
        #expect(merged.first?.steps.map(\.id) == ["seq-1752", "seq-2685"])
    }

    @Test("a gap page keeps the newest turn, and the backfill joins its prompt without losing its end")
    func gapThenBackfillKeepsOneTurnSeven() {
        // The reported night in order. A delta after the phone was away holds
        // only the newest turn's answer and ending -- no prompt. It used to be
        // swallowed by turn 5. Then the older page supplies the prompt and the
        // turn's start; that must join the same turn, not make a second one.
        let five = turn(
            5,
            prompts: [1164],
            steps: [1752],
            startedAt: 100,
            endedAt: 200,
            ended: "completed",
            firstSeq: 1161,
        )
        let gap = turn(
            7,
            steps: [3524],
            startedAt: 500,
            endedAt: 600,
            ended: "completed",
            firstSeq: 3524,
        )

        let afterGap = mergeTurns(cached: [five], fresh: [gap])

        #expect(afterGap.map(\.turn) == [5, 7])
        #expect(afterGap[0].steps.map(\.id) == ["seq-1752"])
        #expect(afterGap[1].steps.map(\.id) == ["seq-3524"])

        let six = turn(
            6,
            prompts: [1759],
            steps: [2685],
            startedAt: 200,
            endedAt: 300,
            ended: "completed",
            firstSeq: 1756,
        )
        let sevenPromptOnly = turn(7, prompts: [2693], startedAt: 400, firstSeq: 2690)
        let merged = mergeTurns(cached: afterGap, fresh: [six, sevenPromptOnly])

        #expect(merged.map(\.turn) == [5, 6, 7])
        #expect(merged[2].prompts.map(\.id) == ["seq-2693"])
        #expect(merged[2].steps.map(\.id) == ["seq-3524"])
        #expect(merged[2].endedAt == date(600))
        #expect(merged[2].isRunning == false)
        #expect(merged[2].lastTurn == 7)
    }

    @Test("a copy that names a chain's last turn joins the chain instead of appearing twice")
    func copyJoiningChain() {
        let asked = turn(2, prompts: [10], steps: [11], ended: "completed", firstSeq: 10)
        let carried = turn(3, steps: [20], ended: "completed", firstSeq: 20)
        let chain = mergeTurns(cached: [], fresh: [asked, carried])
        #expect(chain.count == 1)
        #expect(chain.first?.lastTurn == 3)

        // A later page brings turn 3's prompt and another step under the number
        // the chain absorbed. That is the same turn, not a second row.
        let late = turn(3, prompts: [30], steps: [21])
        let merged = mergeTurns(cached: chain, fresh: [late])

        #expect(merged.count == 1)
        #expect(merged.first?.turn == 2)
        #expect(merged.first?.lastTurn == 3)
        #expect(merged.first?.prompts.map(\.id) == ["seq-10", "seq-30"])
        #expect(merged.first?.steps.map(\.id) == ["seq-11", "seq-20", "seq-21"])
    }

    @Test("a chain that swallowed a turn still present is given its own steps back")
    func overfoldedChainIsRepaired() {
        let chain = turn(
            5,
            prompts: [1164],
            steps: [1752, 2685, 3524],
            stepCount: 2,
            startedAt: 100,
            endedAt: 300,
            ended: "completed",
            firstSeq: 1161,
            lastTurn: 7,
            endSeq: 2688,
            tokens: 62_750_712,
        )
        let six = turn(
            6,
            prompts: [1759],
            steps: [2685],
            startedAt: 200,
            endedAt: 300,
            ended: "completed",
            firstSeq: 1756,
            endSeq: 2688,
            tokens: 62_750_712,
        )
        let seven = turn(7, prompts: [2693], startedAt: 400, firstSeq: 2690)

        let repaired = repairingOverfoldedChains(in: [chain, six, seven])

        #expect(repaired.count == 3)
        let five = repaired[0]
        #expect(five.turn == 5)
        #expect(five.lastTurn == 5)
        #expect(five.prompts.map(\.id) == ["seq-1164"])
        #expect(five.steps.map(\.id) == ["seq-1752"])
        #expect(five.stepCount == nil)
        #expect(five.isEndInferred)
        #expect(five.endedReason == nil)
        #expect(five.endSeq == nil)
        #expect(five.tokenUsage == nil)
        #expect(five.endedAt == six.beganAt)
        #expect(repaired[1] == six)
        #expect(repaired[2] == seven)
        // An already repaired list has nothing left to change.
        #expect(repairingOverfoldedChains(in: repaired) == repaired)
    }

    @Test("a genuine chain with no standalone copy is not changed")
    func genuineChainIsUntouched() {
        let asked = turn(2, prompts: [10], steps: [11], ended: "completed", firstSeq: 10)
        let carried = turn(3, steps: [20], ended: "completed", firstSeq: 20)
        let chain = mergeTurns(cached: [], fresh: [asked, carried])

        #expect(repairingOverfoldedChains(in: chain) == chain)
    }

    @Test("the un-watermarked ending repairs both the newest run and its over-folded chain")
    func endingRepairsNewestAndChain() {
        // The cache after the reported night: turn 5 swallowed turns 6 and 7,
        // and a backfill page brought turns 6 and 7 back. Turn 7 has its prompt
        // and no ending. The full read the fallback makes carries the final
        // answer and the `turn/end`; merging it must both end turn 7 and give
        // turn 5 its own steps back.
        let chain = turn(
            5,
            prompts: [1164],
            steps: [1752, 2685, 3524],
            startedAt: 100,
            endedAt: 300,
            ended: "completed",
            firstSeq: 1161,
            lastTurn: 7,
            endSeq: 2688,
            tokens: 62_750_712,
        )
        let six = turn(
            6,
            prompts: [1759],
            steps: [2685],
            startedAt: 200,
            endedAt: 300,
            ended: "completed",
            firstSeq: 1756,
        )
        let seven = turn(7, prompts: [2693], startedAt: 400, firstSeq: 2690)
        let freshSeven = turn(
            7,
            steps: [3524],
            startedAt: 500,
            endedAt: 600,
            ended: "completed",
            firstSeq: 3524,
            endSeq: 600,
        )

        let merged = mergeTurns(cached: [chain, six, seven], fresh: [freshSeven])

        #expect(merged.count == 3)
        #expect(merged[0].turn == 5)
        #expect(merged[0].steps.map(\.id) == ["seq-1752"])
        #expect(merged[0].isEndInferred)
        #expect(merged[1].turn == 6)
        #expect(merged[2].turn == 7)
        #expect(merged[2].endedAt == date(600))
        #expect(merged[2].endedReason == "completed")
        #expect(merged[2].steps.map(\.id) == ["seq-3524"])
        #expect(merged[2].isRunning == false)
    }

    @Test("a host-confirmed stop settles the newest run without inventing a duration")
    func confirmedStopSettlesNewest() {
        let done = turn(
            1,
            prompts: [10],
            steps: [11],
            startedAt: 10,
            endedAt: 20,
            ended: "completed",
            firstSeq: 10,
        )
        let running = turn(2, prompts: [20], startedAt: 30, firstSeq: 30)
        let at = date(40)

        let settled = settlingConfirmedRuns(in: [done, running], at: at)

        #expect(settled.count == 2)
        #expect(settled[0] == done)
        #expect(settled[1].endedAt == at)
        #expect(settled[1].isEndInferred)
        #expect(settled[1].endedReason == nil)
        #expect(settled[1].endSeq == nil)
        #expect(settled[1].isRunning == false)
        #expect(settlingConfirmedRuns(in: settled, at: at) == settled)
    }
}
