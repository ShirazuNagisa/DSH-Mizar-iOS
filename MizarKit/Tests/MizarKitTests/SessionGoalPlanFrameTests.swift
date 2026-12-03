//
//  SessionGoalPlanFrameTests.swift
//  MizarKitTests
//
//  The one door between `session.goalPlan` and the app's goal cards.
//
//  The cases here are the ones the desktop can actually answer with: both
//  fields, neither field, a phase or step status this build does not know, and
//  the millisecond stamps it sends. Each of them is a state a card has to draw,
//  and getting one wrong is a card that is silently absent or wrong rather than
//  an error anyone sees.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("SessionGoalPlanFrame")
struct SessionGoalPlanFrameTests {
    /// Decode one answer from wire JSON.
    private func decode(_ json: String) throws -> SessionGoalPlanFrame {
        try JSONDecoder().decode(SessionGoalPlanFrame.self, from: Data(json.utf8))
    }

    @Test("decodes a goal and a plan with every field")
    func fullFrame() throws {
        let frame = try decode("""
        {
          "sessionId": "dsh:abc",
          "goal": {
            "id": "goal-1",
            "revision": 3,
            "objective": "ship the iOS goal cards",
            "phase": "blocked",
            "blockedReason": "waiting for the desk",
            "roundsStarted": 2,
            "maxGoalRounds": 12,
            "createdAt": 1796000000000,
            "updatedAt": 1796000123500
          },
          "plan": {
            "steps": [
              {"content": "read the wire", "status": "completed"},
              {"content": "draw the card", "status": "in_progress"},
              {"content": "wire the read", "status": "pending"}
            ]
          }
        }
        """)

        #expect(frame.sessionId == "dsh:abc")
        let goal = try #require(frame.goal)
        #expect(goal.id == "goal-1")
        #expect(goal.revision == 3)
        #expect(goal.objective == "ship the iOS goal cards")
        #expect(goal.phase == .blocked)
        #expect(goal.blockedReason == "waiting for the desk")
        #expect(goal.createdAt == Date(timeIntervalSince1970: 1_796_000_000))
        // Milliseconds round to the nearest second; the cards never draw finer.
        #expect(goal.updatedAt == Date(timeIntervalSince1970: 1_796_000_124))

        let plan = try #require(frame.plan)
        #expect(plan.steps.count == 3)
        #expect(plan.steps.map(\.id) == [0, 1, 2])
        #expect(plan.steps.map(\.status) == [.completed, .inProgress, .pending])
        #expect(plan.completedCount == 1)
        #expect(plan.hasStepInProgress)
    }

    @Test("decodes a session with no goal and no plan")
    func emptyFrame() throws {
        let frame = try decode("""
        {"sessionId": "dsh:empty", "goal": null, "plan": null}
        """)

        #expect(frame.sessionId == "dsh:empty")
        #expect(frame.goal == nil)
        #expect(frame.plan == nil)
    }

    @Test("an unknown phase reads as active instead of failing the frame")
    func unknownPhase() throws {
        let frame = try decode("""
        {
          "sessionId": "dsh:newer",
          "goal": {
            "id": "goal-2",
            "revision": 1,
            "objective": "from a newer computer",
            "phase": "paused_by_operator",
            "blockedReason": null,
            "createdAt": 1796000000000,
            "updatedAt": 1796000000000
          },
          "plan": null
        }
        """)

        #expect(frame.goal?.phase == .active)
        #expect(frame.goal?.blockedReason == nil)
    }

    @Test("an unknown step status reads as pending and known ones keep their meaning")
    func unknownStepStatus() throws {
        let frame = try decode("""
        {
          "sessionId": "dsh:newer",
          "goal": null,
          "plan": {
            "steps": [
              {"content": "done", "status": "completed"},
              {"content": "deferred", "status": "deferred"},
              {"content": "running", "status": "in_progress"}
            ]
          }
        }
        """)

        let plan = try #require(frame.plan)
        #expect(plan.steps.map(\.status) == [.completed, .pending, .inProgress])
        #expect(plan.completedCount == 1)
    }

    @Test("millisecond stamps become dates at second precision")
    func millisecondTimes() throws {
        let frame = try decode("""
        {
          "sessionId": "dsh:time",
          "goal": {
            "id": "goal-3",
            "revision": 1,
            "objective": "time",
            "phase": "complete",
            "blockedReason": null,
            "createdAt": 1700000000599,
            "updatedAt": 1700000000400
          },
          "plan": null
        }
        """)

        #expect(frame.goal?.createdAt == Date(timeIntervalSince1970: 1_700_000_001))
        #expect(frame.goal?.updatedAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test("a goal with no optional fields still decodes into a drawable value")
    func sparseGoal() throws {
        let frame = try decode("""
        {"sessionId": "dsh:sparse", "goal": {}, "plan": {}}
        """)

        #expect(frame.goal?.id == "")
        #expect(frame.goal?.phase == .active)
        #expect(frame.plan?.steps.isEmpty == true)
    }

    @Test("goalPlan sends session.goalPlan and decodes its answer")
    func connectionCall() async throws {
        let transport = StubTransport { text in
            guard let type = frameType(of: text) else { return [] }
            if type == "hello" { return [welcomeFrame()] }
            guard type == "session.goalPlan" else { return [] }
            let id = correlationId(of: text) ?? ""
            return [okFrame(id: id, result: json([
                "sessionId": .string("dsh:abc"),
                "goal": .object([
                    "id": .string("goal-9"),
                    "revision": .number(2),
                    "objective": .string("walk the wire"),
                    "phase": .string("paused"),
                    "blockedReason": .null,
                    "createdAt": .number(1_796_000_000_000),
                    "updatedAt": .number(1_796_000_100_000),
                ]),
                "plan": .object([
                    "steps": .array([
                        .object(["content": .string("first"), "status": .string("pending")]),
                    ]),
                ]),
            ]))]
        }
        let connection = MizarConnection(
            configuration: .init(authority: "127.0.0.1:19390", token: "mz_test", requestTimeout: .seconds(5)),
            makeTransport: { transport },
        )
        _ = try await connection.connect()

        let frame = try await connection.goalPlan(sessionId: "dsh:abc")

        #expect(frame.sessionId == "dsh:abc")
        #expect(frame.goal?.id == "goal-9")
        #expect(frame.goal?.phase == .paused)
        #expect(frame.plan?.steps.first?.content == "first")

        let sent = await transport.sent
        let request = try #require(sent.last { frameType(of: $0) == "session.goalPlan" })
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(request.utf8))
        #expect(value["payload"]?["sessionId"]?.stringValue == "dsh:abc")
    }

    @Test("a host that does not implement the method throws rather than decoding nothing")
    func notImplemented() async throws {
        let transport = StubTransport { text in
            guard let type = frameType(of: text) else { return [] }
            if type == "hello" { return [welcomeFrame()] }
            let id = correlationId(of: text) ?? ""
            return [errorFrame(code: "NOT_IMPLEMENTED", message: "no goal plan", id: id)]
        }
        let connection = MizarConnection(
            configuration: .init(authority: "127.0.0.1:19390", token: "mz_test", requestTimeout: .seconds(5)),
            makeTransport: { transport },
        )
        _ = try await connection.connect()

        await #expect(throws: MizarError.self) {
            _ = try await connection.goalPlan(sessionId: "dsh:old")
        }
    }
}
