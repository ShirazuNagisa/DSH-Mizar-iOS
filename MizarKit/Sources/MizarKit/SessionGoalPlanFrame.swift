//
//  SessionGoalPlanFrame.swift
//  MizarKit
//
//  The host's answer to `session.goalPlan`, as values the app can draw.
//
//  The app has had a goal card and a plan card since before the computer could
//  answer for them; this is the one door between the wire and those cards. The
//  wire shape is the desktop's, so it is decoded here once rather than in every
//  screen that reads a goal.
//
//  Two rules decide this file. A field the host has not filled in yet is not a
//  reason to draw nothing -- "no goal" and "a goal with no revision" are the
//  same picture on a phone -- so each field has a defined fallback. And an
//  unknown enum case is not a decode failure: a phase or a step status this
//  build has never heard of is drawn as the closest safe state rather than
//  swallowed, because one word from a newer computer must not blank a card the
//  phone can otherwise draw.
//

import Foundation

/// One session's goal and plan, as the host last described them.
///
/// Decodes `session.goalPlan`'s answer. `goal` is `nil` when the session has no
/// goal, and `plan` is `nil` when it has no plan -- both ordinary states, not
/// failures.
public struct SessionGoalPlanFrame: Decodable, Sendable, Equatable {
    /// The session the frame is about.
    public let sessionId: String
    /// The goal, when there is one.
    public let goal: SessionGoal?
    /// The plan, when there is one.
    public let plan: SessionPlan?

    public init(sessionId: String, goal: SessionGoal? = nil, plan: SessionPlan? = nil) {
        self.sessionId = sessionId
        self.goal = goal
        self.plan = plan
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, goal, plan
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        goal = try container.decodeIfPresent(WireGoal.self, forKey: .goal)?.value
        plan = try container.decodeIfPresent(WirePlan.self, forKey: .plan)?.value
    }
}

// MARK: - The wire

/// The host's goal object.
///
/// Every field is optional because the desktop composes them from separate
/// projections, and an answer that carries less is still an answer. The ones
/// that are genuinely required are given a stand-in rather than failing the
/// decode -- see ``value``.
private struct WireGoal: Decodable {
    let id: String?
    let revision: Int?
    let objective: String?
    let phase: String?
    let blockedReason: String?
    let createdAt: Double?
    let updatedAt: Double?

    /// The app's value for this goal.
    var value: SessionGoal {
        SessionGoal(
            id: id ?? "",
            revision: revision ?? 1,
            objective: objective ?? "",
            phase: SessionGoalPhase(wire: phase),
            blockedReason: blockedReason,
            createdAt: Self.date(milliseconds: createdAt),
            updatedAt: Self.date(milliseconds: updatedAt),
        )
    }

    /// Epoch milliseconds as a `Date`.
    ///
    /// The wire sends milliseconds; nothing on the phone draws them finer than a
    /// second (the cards print a relative time), so the division rounds and the
    /// sub-second digits the host also uses for ordering do not turn into
    /// fractions this app would have to compare.
    private static func date(milliseconds: Double?) -> Date {
        Date(timeIntervalSince1970: ((milliseconds ?? 0) / 1000).rounded())
    }
}

/// The host's plan object.
private struct WirePlan: Decodable {
    let steps: [WireStep]?

    var value: SessionPlan {
        let steps = (steps ?? []).enumerated().map { index, step in
            SessionPlanStep(id: index, content: step.content ?? "", status: step.statusValue)
        }
        return SessionPlan(steps: steps)
    }
}

/// One step of the host's plan.
private struct WireStep: Decodable {
    let content: String?
    let status: String?

    var statusValue: SessionPlanStepStatus {
        guard let status, let value = SessionPlanStepStatus(rawValue: status) else {
            // An unknown status is drawn as "not started yet". The step is not
            // lost, and the card does not claim work is done that this build
            // cannot confirm -- the only two honest choices, and this is the
            // quiet one.
            return .pending
        }
        return value
    }
}

extension SessionGoalPhase {
    /// The app's phase for a wire word.
    ///
    /// An unknown phase reads as ``active``: it is the state a goal is in when
    /// nothing is stopping it, so a phrase from a newer computer draws the goal
    /// as running rather than dropping it. A phase this build already knows
    /// keeps its meaning; no cases are added here, because a case the rest of
    /// the app has never seen would only move the same fallback one level down.
    init(wire: String?) {
        guard let wire, let value = SessionGoalPhase(rawValue: wire) else {
            self = .active
            return
        }
        self = value
    }
}
