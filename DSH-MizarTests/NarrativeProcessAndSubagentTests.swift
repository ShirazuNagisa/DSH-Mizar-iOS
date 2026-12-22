//
//  NarrativeProcessAndSubagentTests.swift
//  DSH-MizarTests
//
//  The process drawer's edge mask, and which subagent rows can be opened.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

struct NarrativeProcessAndSubagentTests {
    @Test("drawer edge flags at the top, the middle, the bottom, and a short list")
    func drawerEdgeFlags() {
        let top = NarrativeDrawerEdgeState.compute(
            contentOffsetY: 0,
            contentHeight: 800,
            containerHeight: 240,
        )
        #expect(top.hasContentAbove == false)
        #expect(top.hasContentBelow == true)

        let middle = NarrativeDrawerEdgeState.compute(
            contentOffsetY: 120,
            contentHeight: 800,
            containerHeight: 240,
        )
        #expect(middle.hasContentAbove == true)
        #expect(middle.hasContentBelow == true)

        // 1.5pt short of the resting offset. The 2pt slack must still read
        // this as the bottom, so the last line is not feathered away.
        let content: CGFloat = 800
        let container: CGFloat = 240
        let bottom = NarrativeDrawerEdgeState.compute(
            contentOffsetY: (content - container) - 1.5,
            contentHeight: content,
            containerHeight: container,
        )
        #expect(bottom.hasContentAbove == true)
        #expect(bottom.hasContentBelow == false)

        let short = NarrativeDrawerEdgeState.compute(
            contentOffsetY: 0,
            contentHeight: 180,
            containerHeight: 240,
        )
        #expect(short.hasContentAbove == false)
        #expect(short.hasContentBelow == false)
    }

    @Test("a native child is read-only")
    func nativeSubagentIsNotClickable() {
        let entries = SessionSubagentEntry.entries(
            nativeRows: [nativeRow(id: "child-1", title: "Reader")],
            narrative: NarrativeState(sessionId: "parent"),
            snapshots: [:],
        )
        #expect(entries.map(\.id) == ["child-1"])
        #expect(entries[0].isClickable == false)
        #expect(entries[0].delegationTarget == nil)
    }

    @Test("a remote hop with no native child is one clickable row")
    func remoteHopIsClickable() {
        let target = delegation(sessionId: "remote-1")
        let entries = SessionSubagentEntry.entries(
            nativeRows: [],
            narrative: narrative(with: target),
            snapshots: [:],
        )
        #expect(entries.map(\.id) == ["remote-1"])
        #expect(entries[0].isClickable == true)
        #expect(entries[0].delegationTarget == target)
    }

    @Test("a session that is both a native child and a remote hop is one clickable row")
    func nativeAndRemoteMerge() {
        let target = delegation(sessionId: "shared")
        let entries = SessionSubagentEntry.entries(
            nativeRows: [nativeRow(id: "shared", title: "Parser")],
            narrative: narrative(with: target),
            snapshots: [:],
        )
        #expect(entries.count == 1)
        #expect(entries[0].id == "shared")
        #expect(entries[0].name == "Parser")
        #expect(entries[0].isClickable == true)
        #expect(entries[0].delegationTarget == target)
    }

    private func nativeRow(id: String, title: String) -> SessionRow {
        SessionRow(
            sessionId: id,
            updatedAt: 0,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: nil,
            parentSessionId: "parent",
            origin: "subagent",
            title: title,
        )
    }

    private func delegation(sessionId: String) -> DelegationTarget {
        DelegationTarget(
            delegationId: "delegation-\(sessionId)",
            route: "remote",
            targetHostId: "host-1",
            targetHostName: "Studio Mac",
            targetEngine: "codex",
            targetSessionId: sessionId,
            archived: false,
        )
    }

    private func narrative(with target: DelegationTarget) -> NarrativeState {
        let action = NarrativeAction(
            id: "hop-\(target.targetSessionId)",
            kind: .remote,
            status: .done,
            presentText: "Asking Studio Mac",
            pastText: "Asked Studio Mac",
            delegation: target,
        )
        let segment = TurnNarrativeSegment(
            segmentId: "segment-1",
            phase: .completed,
            focus: "Done",
            startedAt: 0,
            items: [action],
        )
        return NarrativeState(sessionId: "parent", segments: [segment])
    }

    @MainActor
    @Test("env-gated 3x visual audit renders new orbs, cards, classic chips, dividers, and drawer")
    func renderStreamPolishAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_STREAM_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }

        let output = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let now = Date()
        let model = AppModel(conversations: InMemoryConversationCache())
        let tasks: [SessionBackgroundTask] = [
            SessionBackgroundTask(
                id: "job-1",
                kind: "bash",
                label: "cargo test --workspace --all-targets",
                status: .running,
                startedAt: now.addingTimeInterval(-42),
            ),
            SessionBackgroundTask(
                id: "job-2",
                kind: "bash",
                label: "python3 tools/replay/v2/eval.py --split holdout",
                status: .completed,
                startedAt: now.addingTimeInterval(-190),
                finishedAt: now.addingTimeInterval(-70),
                exitCode: 0,
            ),
            SessionBackgroundTask(
                id: "job-3",
                kind: "bash",
                label: "swift test --filter LocalizationParity",
                status: .failed,
                startedAt: now.addingTimeInterval(-320),
                finishedAt: now.addingTimeInterval(-305),
                detail: "exit status 1",
                exitCode: 1,
            ),
            SessionBackgroundTask(
                id: "job-4",
                kind: "bash",
                label: "tail -f /tmp/train.log",
                status: .killed,
                startedAt: now.addingTimeInterval(-500),
                finishedAt: now.addingTimeInterval(-410),
                detail: "stopped by user",
            ),
        ]

        let goal = SessionGoal(
            id: "g1",
            revision: 1,
            objective: "完成 iOS 会话流与顶部圆珠体验升级",
            phase: .active,
            createdAt: now.addingTimeInterval(-600),
            updatedAt: now,
        )
        let plan = SessionPlan(steps: [
            SessionPlanStep(id: 0, content: "修复展开穿模与动态羽化", status: .completed),
            SessionPlanStep(id: 1, content: "收口 4 类会话分割线", status: .inProgress),
            SessionPlanStep(id: 2, content: "顶部圆珠集成子代理与后台任务", status: .pending),
        ])
        let git = WorkspaceGitStatus(files: 5, additions: 312, deletions: 48)
        let remoteProvenance = DelegationProvenance(
            delegationId: "del-in",
            route: "local",
            callerHostId: "host-self",
            callerHostName: "MacBook Pro",
            callerEngine: "dsh",
            callerSessionId: "caller-1",
            callerTitle: "主控会话",
            promptPreview: "排查 iOS 快照渲染并更新文档",
        )
        let outboundNarrative = NarrativeState(
            sessionId: "parent",
            segments: [
                TurnNarrativeSegment(
                    segmentId: "seg-1",
                    turn: 1,
                    anchorSeq: 1,
                    phase: .running,
                    focus: "正在汇总跨机测试与重构改动",
                    startedAt: Int64(now.addingTimeInterval(-95).timeIntervalSince1970 * 1000),
                    items: [
                        NarrativeAction(
                            id: "a1",
                            kind: .remote,
                            status: .running,
                            presentText: "正在委派 Studio Mac 执行编译验证",
                            pastText: "已委派 Studio Mac 执行编译验证",
                            startedAt: Int64(now.addingTimeInterval(-48).timeIntervalSince1970 * 1000),
                            longRunning: true,
                            delegation: DelegationTarget(
                                delegationId: "d1",
                                route: "lan",
                                targetHostId: "host-studio",
                                targetHostName: "Studio Mac",
                                targetEngine: "claude",
                                targetSessionId: "remote-live-1",
                                archived: false,
                            ),
                        ),
                        NarrativeAction(
                            id: "a2",
                            kind: .remote,
                            status: .done,
                            presentText: "正在委派本机 Codex 核对接口",
                            pastText: "已委派本机 Codex 核对接口",
                            startedAt: Int64(now.addingTimeInterval(-90).timeIntervalSince1970 * 1000),
                            endedAt: Int64(now.addingTimeInterval(-60).timeIntervalSince1970 * 1000),
                            delegation: DelegationTarget(
                                delegationId: "d2",
                                route: "local",
                                targetHostId: nil,
                                targetHostName: "本机",
                                targetEngine: "codex",
                                targetSessionId: "remote-done-2",
                                archived: true,
                            ),
                        ),
                    ],
                ),
            ],
        )

        func dockScene(_ presentation: SessionTopDockPresentation, dark: Bool) -> AnyView {
            AnyView(
                ZStack(alignment: .top) {
                    (dark ? Color(red: 0.05, green: 0.055, blue: 0.07) : Color(red: 0.95, green: 0.96, blue: 0.98))
                        .ignoresSafeArea()
                    SessionTopStatusDock(
                        goal: goal,
                        plan: plan,
                        subagentsCount: 2,
                        subagentsRunningCount: 1,
                        backgroundTasksCount: tasks.count,
                        backgroundTasksRunningCount: 1,
                        backgroundTasksHasFailure: true,
                        workspaceGit: git,
                        presentation: presentation,
                        remoteProvenance: remoteProvenance,
                        goalCard: { EmptyView() },
                        planCard: { EmptyView() },
                        subagentsCard: {
                            AnyView(SessionSubagentsCard(
                                sessionId: "parent",
                                narrative: outboundNarrative,
                                onOpenDelegation: { _ in },
                                onCollapse: {},
                            ))
                        },
                        backgroundTasksCard: {
                            AnyView(SessionBackgroundTasksCard(
                                tasks: tasks,
                                onCollapse: {},
                            ))
                        },
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
                .environment(model)
                .environment(\.composerStyleOverride, .appleDesign),
            )
        }

        let dividersScene = AnyView(
            ZStack(alignment: .top) {
                Color(red: 0.05, green: 0.055, blue: 0.07).ignoresSafeArea()
                VStack(spacing: 12) {
                    ForEach(ConversationNoticeFold.fold([
                        .notice(id: "d1", text: "mizar:compacted", at: now),
                        .notice(id: "d2", text: "mizar:model:anthropic/Claude Sonnet 4", at: now.addingTimeInterval(10)),
                        .notice(id: "d3", text: "mizar:effort:high", at: now.addingTimeInterval(20)),
                        .notice(id: "d4", text: "mizar:model-effort:openai/GPT-5|max", at: now.addingTimeInterval(30)),
                        .notice(id: "d5", text: "synthetic message", at: now.addingTimeInterval(35)),
                        .notice(id: "d6", text: "mizar:compacting", at: now.addingTimeInterval(40)),
                    ])) { item in
                        ConversationRow(item: item)
                    }
                }
                .padding(16)
            }
            .environment(model)
            .environment(\.composerStyleOverride, .appleDesign),
        )

        let classicRowScene = AnyView(
            ZStack(alignment: .top) {
                Color(red: 0.95, green: 0.96, blue: 0.98).ignoresSafeArea()
                VStack(spacing: 10) {
                    SessionTopStatusRow(
                        goal: goal,
                        plan: plan,
                        openCard: .backgroundTasks,
                        scrolls: false,
                        provenance: remoteProvenance,
                        subagentsCount: 2,
                        subagentsRunningCount: 1,
                        backgroundTasksCount: tasks.count,
                        backgroundTasksRunningCount: 1,
                        backgroundTasksHasFailure: true,
                        onToggle: { _ in },
                    )
                    SessionBackgroundTasksCard(tasks: tasks)
                        .padding(.horizontal, 16)
                }
                .padding(.top, 12)
            }
            .environment(model)
            .environment(\.composerStyleOverride, .classic),
        )

        let drawerSegment = TurnNarrativeSegment(
            segmentId: "seg-drawer",
            turn: 2,
            anchorSeq: 10,
            phase: .completed,
            focus: "已修复过程抽屉展开穿模与边缘羽化",
            summary: "已修复过程抽屉展开穿模与边缘羽化",
            startedAt: Int64(now.addingTimeInterval(-35).timeIntervalSince1970 * 1000),
            endedAt: Int64(now.timeIntervalSince1970 * 1000),
            thinking: NarrativeThinking(active: false, elapsedMs: 1400),
            items: [
                NarrativeAction(
                    id: "r1",
                    kind: .read,
                    status: .done,
                    presentText: "正在分析 NarrativeProcessView.swift",
                    pastText: "已分析 NarrativeProcessView.swift L145-390",
                    fileExt: "swift",
                ),
                NarrativeAction(
                    id: "r2",
                    kind: .edit,
                    status: .done,
                    presentText: "正在修改 NarrativeProcessView.swift",
                    pastText: "已修改 NarrativeProcessView.swift +98 -24",
                    fileExt: "swift",
                ),
                NarrativeAction(
                    id: "r3",
                    kind: .command,
                    status: .done,
                    presentText: "正在运行单元测试",
                    pastText: "已通过 604 项单元测试",
                    startedAt: Int64(now.addingTimeInterval(-20).timeIntervalSince1970 * 1000),
                    endedAt: Int64(now.addingTimeInterval(-5).timeIntervalSince1970 * 1000),
                    longRunning: true,
                ),
            ],
        )

        let drawerScene = AnyView(
            ZStack(alignment: .top) {
                Color(red: 0.05, green: 0.055, blue: 0.07).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Spacer()
                        Text("修复一下展开穿模和边缘模糊")
                            .font(.body)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(ConversationAppleMetrics.nightBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    NarrativeProcessView(
                        segment: drawerSegment,
                        now: now,
                        startsExpanded: true,
                        scrolls: false,
                    )
                    Text("已完成过程抽屉裁剪展开与动态边缘羽化。")
                        .font(.body)
                        .foregroundStyle(.primary)
                }
                .padding(16)
            }
            .environment(model)
            .environment(\.composerStyleOverride, .appleDesign),
        )

        let scenes: [(String, AnyView, CGSize, UIUserInterfaceStyle)] = [
            ("01-orbs-6-collapsed-dark.png", dockScene(.collapsed, dark: true), CGSize(width: 390, height: 120), .dark),
            ("02-peek-subagents-dark.png", dockScene(.peek(.subagents), dark: true), CGSize(width: 390, height: 120), .dark),
            ("03-peek-tasks-light.png", dockScene(.peek(.backgroundTasks), dark: false), CGSize(width: 390, height: 120), .light),
            ("04-expanded-subagents-card-dark.png", dockScene(.expanded(.subagents), dark: true), CGSize(width: 390, height: 280), .dark),
            ("05-expanded-tasks-card-dark.png", dockScene(.expanded(.backgroundTasks), dark: true), CGSize(width: 390, height: 340), .dark),
            ("06-classic-top-row-light.png", classicRowScene, CGSize(width: 430, height: 360), .light),
            ("07-dividers-4-types-dark.png", dividersScene, CGSize(width: 390, height: 260), .dark),
            ("08-narrative-drawer-crisp-dark.png", drawerScene, CGSize(width: 390, height: 320), .dark),
        ]

        for (fileName, view, size, style) in scenes {
            let content = view
                .environment(\.locale, Locale(identifier: "zh-Hans"))
                .environment(\.dynamicTypeSize, .large)
                .environment(\.displayScale, 3)
                .transaction { t in
                    t.disablesAnimations = true
                    t.animation = nil
                }
            let controller = UIHostingController(rootView: content)
            controller.overrideUserInterfaceStyle = style
            controller.safeAreaRegions = []
            controller.view.backgroundColor = .clear
            controller.view.frame = CGRect(origin: .zero, size: size)
            let window: UIWindow
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                window = UIWindow(windowScene: scene)
            } else {
                window = UIWindow(frame: CGRect(origin: .zero, size: size))
            }
            window.frame = CGRect(origin: .zero, size: size)
            window.overrideUserInterfaceStyle = style
            window.backgroundColor = style == .dark ? .black : .white
            window.rootViewController = controller
            window.isHidden = false
            try await Task.sleep(for: .milliseconds(160))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 3
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }
            window.isHidden = true
            window.rootViewController = nil
            let data = try #require(image.pngData())
            try data.write(to: output.appendingPathComponent(fileName), options: .atomic)
        }
    }
}
