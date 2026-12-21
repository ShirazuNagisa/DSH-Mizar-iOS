//
//  LiveTurnBlockSnapshotTests.swift
//  DSH-MizarTests
//
//  One narrative segment column: a row that is still working, two segments,
//  and a settled row with its answer. The wording is the segment's own focus.
//

import MizarKit
import SwiftUI
import Testing
@testable import DSH_Mizar

@MainActor
struct LiveTurnBlockSnapshotTests {
    enum Variant: String, CaseIterable, Sendable {
        case working
        case two
        case frozenWithAnswer
    }

    private func segment(
        _ id: String,
        phase: NarrativePhase,
        focus: String,
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            phase: phase,
            focus: focus,
            startedAt: 1_700_000_000_000,
            endedAt: phase == .completed ? 1_700_000_040_000 : nil,
        )
    }

    private func block(_ variant: Variant) -> some View {
        let segments: [TurnNarrativeSegment]
        let answers: [String: NarrativeAnswerState]
        switch variant {
        case .working:
            segments = [segment("a", phase: .running, focus: "Thinking")]
            answers = [:]
        case .two:
            segments = [
                segment("a", phase: .completed, focus: "Read the file"),
                segment("b", phase: .running, focus: "Editing"),
            ]
            answers = [:]
        case .frozenWithAnswer:
            segments = [segment("a", phase: .completed, focus: "Done")]
            answers = [
                "a": NarrativeAnswerState(
                    segmentId: "a",
                    text: "三处都改完了，测试全绿。",
                    final: true,
                ),
            ]
        }
        return ZStack(alignment: .topLeading) {
            Color(.systemBackground)
            NarrativeSegmentColumn(
                segments: segments,
                answers: answers,
                now: Date(timeIntervalSince1970: 1_700_000_076),
            )
        }
        .frame(width: 360, height: 120)
        .environment(\.composerStyleOverride, .classic)
    }

    @Test(arguments: Variant.allCases)
    func liveTurnBlock(_ variant: Variant) throws {
        _ = try SnapshotHarness.assertSnapshot(
            of: block(variant),
            named: "live-turn-block-\(variant.rawValue)",
            size: CGSize(width: 360, height: 120),
        )
    }
}
