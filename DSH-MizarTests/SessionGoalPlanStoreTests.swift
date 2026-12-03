//
//  SessionGoalPlanStoreTests.swift
//  DSH-MizarTests
//
//  The goal store's one writer, from the host's answer.
//
//  The cards are drawn from this store, so the rules the writer keeps are the
//  rules the screen keeps: applying an answer twice changes nothing, an answer
//  with no steps draws no card, and an answer filed under no session is dropped
//  rather than written to the empty key.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Session goal and plan store")
struct SessionGoalPlanStoreTests {
    private func goal(id: String = "goal-1", phase: SessionGoalPhase = .active) -> SessionGoal {
        SessionGoal(
            id: id,
            revision: 1,
            objective: "wire the goal cards",
            phase: phase,
            blockedReason: nil,
            createdAt: Date(timeIntervalSince1970: 1_796_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_796_000_100),
        )
    }

    private func plan(_ statuses: [SessionPlanStepStatus]) -> SessionPlan {
        SessionPlan(steps: statuses.enumerated().map { index, status in
            SessionPlanStep(id: index, content: "step \(index)", status: status)
        })
    }

    @Test("applying a frame stores the goal and the plan under its session")
    func appliesFrame() {
        let store = SessionGoalPlanStore()
        let frame = SessionGoalPlanFrame(
            sessionId: "dsh:abc",
            goal: goal(),
            plan: plan([.completed, .inProgress]),
        )

        #expect(store.apply(frame))
        #expect(store.goal(for: "dsh:abc") == goal())
        #expect(store.plan(for: "dsh:abc") == plan([.completed, .inProgress]))
        #expect(store.goal(for: "dsh:other") == nil)
    }

    @Test("applying the same frame again leaves the same state")
    func idempotent() {
        let store = SessionGoalPlanStore()
        let frame = SessionGoalPlanFrame(
            sessionId: "dsh:abc",
            goal: goal(),
            plan: plan([.pending]),
        )

        store.apply(frame)
        let once = (store.goal(for: "dsh:abc"), store.plan(for: "dsh:abc"))
        store.apply(frame)
        let twice = (store.goal(for: "dsh:abc"), store.plan(for: "dsh:abc"))

        #expect(once == twice)
    }

    @Test("a plan with no steps is not stored, so no empty card is drawn")
    func emptyPlanIsNotStored() {
        let store = SessionGoalPlanStore()
        store.apply(SessionGoalPlanFrame(
            sessionId: "dsh:abc",
            goal: goal(),
            plan: plan([.pending]),
        ))

        // The host answering with an empty plan is the turn having no steps,
        // not a plan with a blank card.
        store.apply(SessionGoalPlanFrame(
            sessionId: "dsh:abc",
            goal: goal(),
            plan: SessionPlan(steps: []),
        ))

        #expect(store.plan(for: "dsh:abc") == nil)
        #expect(store.goal(for: "dsh:abc") == goal())
    }

    @Test("a frame that names no session is dropped instead of filed under the empty key")
    func namelessFrameIsDropped() {
        let store = SessionGoalPlanStore()

        #expect(!store.apply(SessionGoalPlanFrame(sessionId: "", goal: goal(), plan: plan([.pending]))))
        #expect(store.goal(for: "") == nil)
        #expect(store.plan(for: "") == nil)
    }

    @Test("a frame with no goal clears the goal for that session")
    func noGoalClears() {
        let store = SessionGoalPlanStore()
        store.apply(SessionGoalPlanFrame(sessionId: "dsh:abc", goal: goal(), plan: plan([.pending])))

        // Only a *successful* answer is applied, and an answer saying "no goal"
        // is the host's current truth: the goal is gone. A failed read never
        // reaches this method.
        store.apply(SessionGoalPlanFrame(sessionId: "dsh:abc", goal: nil, plan: nil))

        #expect(store.goal(for: "dsh:abc") == nil)
        #expect(store.plan(for: "dsh:abc") == nil)
    }
}
