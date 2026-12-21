//
//  ConversationStreamSnapshotTests.swift
//  DSH-MizarTests
//
//  The narrative row's shapes: a segment that has just started, one that is
//  still working, and one whose answer has settled. Apple Design and Classic
//  share NarrativeProcessView; these references stay on Classic.
//
//  `working` and `settledExpanded` carry a real action list. The expanded
//  case passes `scrolls: false` because ImageRenderer cannot draw a
//  ScrollView; the rows themselves are what the reference pins. The visual
//  audit renders the same list inside the feathered scroller.
//

import MizarKit
import SwiftUI
import Testing
@testable import DSH_Mizar

/// One pinned instant, shared by the stream snapshots and the visual audit.
enum NarrativeSnapshotFixture {
    /// 2023-11-14 22:21:16 UTC. Far from "now", so a stray `Date()` cannot match.
    static let now = Date(timeIntervalSince1970: 1_700_000_076)
    static let startedAt: Int64 = 1_700_000_000_000
    static let endedAt: Int64 = 1_700_000_076_000
    static let groupID = "group:theme"

    static let focus = "我先看一下现有的实现，再把三处改掉。"
    static let summary = "三处都改完了，测试全绿。"

    static func workingSegment() -> TurnNarrativeSegment {
        segment(
            phase: .running,
            focus: focus,
            summary: nil,
            endedAt: nil,
            thinking: NarrativeThinking(active: true, startedAt: 1_700_000_070_000),
        )
    }

    static func settledSegment() -> TurnNarrativeSegment {
        segment(
            phase: .completed,
            focus: summary,
            summary: summary,
            endedAt: endedAt,
            thinking: NarrativeThinking(active: false, elapsedMs: 18_000),
        )
    }

    static func richItems() -> [NarrativeAction] {
        let read = NarrativeAction(
            id: "read-process",
            kind: .read,
            status: .done,
            presentText: "正在读取 NarrativeProcessView.swift",
            pastText: "读取了 NarrativeProcessView.swift",
            target: "NarrativeProcessView.swift",
            fileExt: "swift",
            startedAt: startedAt + 1_000,
            endedAt: startedAt + 4_000,
        )
        let edit = NarrativeAction(
            id: "edit-detail",
            kind: .edit,
            status: .done,
            presentText: "正在修改 SessionDetailView.swift +2340 -42",
            pastText: "修改了 SessionDetailView.swift +2340 -42",
            target: "SessionDetailView.swift",
            fileExt: "swift",
            addedLines: 2340,
            deletedLines: 42,
            startedAt: startedAt + 5_000,
            endedAt: startedAt + 20_000,
        )
        let group = NarrativeAction(
            id: groupID,
            kind: .group,
            status: .done,
            presentText: "正在查阅 Theme.swift（2 处）",
            pastText: "已查阅 Theme.swift（2 处）",
            target: "Theme.swift",
            fileExt: "swift",
            startedAt: startedAt + 21_000,
            endedAt: startedAt + 28_000,
            children: [
                NarrativeAction(
                    id: "theme-color",
                    kind: .search,
                    status: .done,
                    presentText: "正在查阅 Theme.swift 的配色",
                    pastText: "查阅了 Theme.swift 的配色",
                    target: "Theme.swift",
                    fileExt: "swift",
                    startedAt: startedAt + 21_000,
                    endedAt: startedAt + 24_000,
                ),
                NarrativeAction(
                    id: "theme-radius",
                    kind: .read,
                    status: .done,
                    presentText: "正在读取 Theme.swift 的圆角",
                    pastText: "读取了 Theme.swift 的圆角",
                    target: "Theme.swift",
                    fileExt: "swift",
                    startedAt: startedAt + 24_000,
                    endedAt: startedAt + 28_000,
                ),
            ],
        )
        let failed = NarrativeAction(
            id: "cmd-failed",
            kind: .command,
            status: .failed,
            presentText: "正在运行 swift test",
            pastText: "swift test 没有通过",
            target: "swift test",
            fileExt: "sh",
            startedAt: startedAt + 29_000,
            endedAt: startedAt + 40_000,
        )
        let rejected = NarrativeAction(
            id: "tool-rejected",
            kind: .tool,
            status: .rejected,
            presentText: "正在改写服务器密钥",
            pastText: "改写服务器密钥被拒绝",
            target: "servers-ssh.md",
            startedAt: startedAt + 41_000,
            endedAt: startedAt + 48_000,
        )
        let remote = NarrativeAction(
            id: "remote-studio",
            kind: .remote,
            status: .done,
            presentText: "正在委派给 Studio",
            pastText: "已委派给 Studio",
            target: "Studio",
            startedAt: startedAt + 49_000,
            endedAt: startedAt + 60_000,
            delegation: DelegationTarget(
                delegationId: "del-studio",
                route: "lan",
                targetHostId: "host-studio",
                targetHostName: "Studio",
                targetEngine: "claude",
                targetSessionId: "sess-studio",
                archived: false,
            ),
        )
        let running = NarrativeAction(
            id: "cmd-suite",
            kind: .command,
            status: .running,
            presentText: "正在跑完整的快照套件",
            pastText: "跑完了完整的快照套件",
            target: "scripts/ios.sh",
            fileExt: "sh",
            startedAt: startedAt + 30_000,
            longRunning: true,
        )
        return [read, edit, group, failed, rejected, remote, running]
    }

    private static func segment(
        phase: NarrativePhase,
        focus: String,
        summary: String?,
        endedAt: Int64?,
        thinking: NarrativeThinking?,
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: "segment",
            phase: phase,
            focus: focus,
            summary: summary,
            startedAt: startedAt,
            endedAt: endedAt,
            thinking: thinking,
            items: richItems(),
        )
    }
}

@MainActor
struct ConversationStreamSnapshotTests {
    enum Variant: String, CaseIterable, Sendable {
        case justSent
        case working
        case settled
        case settledExpanded
        case interrupted
        case disconnected
    }

    private func segment(_ variant: Variant) -> TurnNarrativeSegment {
        switch variant {
        case .working:
            return NarrativeSnapshotFixture.workingSegment()
        case .settled, .settledExpanded:
            return NarrativeSnapshotFixture.settledSegment()
        case .justSent:
            return TurnNarrativeSegment(
                segmentId: "segment",
                phase: .starting,
                focus: "",
                startedAt: NarrativeSnapshotFixture.startedAt,
            )
        case .interrupted:
            return TurnNarrativeSegment(
                segmentId: "segment",
                phase: .interrupted,
                focus: "我先看一下现有的实现。",
                startedAt: NarrativeSnapshotFixture.startedAt,
                endedAt: NarrativeSnapshotFixture.endedAt,
            )
        case .disconnected:
            return TurnNarrativeSegment(
                segmentId: "segment",
                phase: .running,
                focus: NarrativeSnapshotFixture.focus,
                startedAt: NarrativeSnapshotFixture.startedAt,
            )
        }
    }

    private func view(_ variant: Variant) -> some View {
        let answer = variant == .settled || variant == .settledExpanded
            ? NarrativeSnapshotFixture.summary
            : ""
        let expanded = variant == .settledExpanded
        return ZStack(alignment: .topLeading) {
            Color(.systemBackground)
            VStack(alignment: .leading, spacing: 8) {
                NarrativeProcessView(
                    segment: segment(variant),
                    answerStreaming: false,
                    offline: variant == .disconnected,
                    now: NarrativeSnapshotFixture.now,
                    startsExpanded: expanded,
                    initialExpandedGroups: expanded ? [NarrativeSnapshotFixture.groupID] : [],
                    scrolls: false,
                )
                if !answer.isEmpty {
                    StreamingAnswerView(text: answer, streaming: false)
                }
            }
            .padding(18)
        }
        .frame(width: 360, height: height(variant))
        .environment(\.composerStyleOverride, .classic)
    }

    private func height(_ variant: Variant) -> CGFloat {
        switch variant {
        case .justSent: return 80
        case .working: return 260
        case .settled: return 140
        case .settledExpanded: return 380
        case .interrupted, .disconnected: return 300
        }
    }

    @Test(arguments: Variant.allCases)
    func conversationStream(_ variant: Variant) throws {
        _ = try SnapshotHarness.assertSnapshot(
            of: view(variant),
            named: "conversation-stream-\(variant.rawValue)",
            size: CGSize(width: 360, height: height(variant)),
        )
    }
}
