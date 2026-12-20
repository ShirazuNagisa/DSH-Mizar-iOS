//
//  SessionTopStatusDockTests.swift
//  DSH-MizarTests
//
//  Stage 2 of the Apple Design top status dock: the pure three-state accordion
//  reducer, the source split between the Apple Design and Classic bottom stacks,
//  and an env-gated dark-mode visual audit.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct SessionTopStatusDockTests {
    // MARK: - State machine

    @Test("collapsed to peek, mutually exclusive peeks, peek to expanded, expanded to collapsed")
    func orbAccordionTransitions() {
        let collapsedToPeek = SessionTopDockReducer.tapOrb(
            .goal,
            current: .collapsed,
            composerFocused: false,
        )
        #expect(collapsedToPeek.next == .peek(.goal))
        #expect(!collapsedToPeek.dismissKeyboard)

        // One peek replaces another; the old orb closes automatically.
        let peekSwitch = SessionTopDockReducer.tapOrb(
            .plan,
            current: .peek(.goal),
            composerFocused: false,
        )
        #expect(peekSwitch.next == .peek(.plan))
        #expect(!peekSwitch.dismissKeyboard)

        // A second tap on the same orb opens its card.
        let peekToExpanded = SessionTopDockReducer.tapOrb(
            .plan,
            current: .peek(.plan),
            composerFocused: false,
        )
        #expect(peekToExpanded.next == .expanded(.plan))
        #expect(!peekToExpanded.dismissKeyboard)

        // A second tap while expanded folds back to the orb row.
        let expandedToCollapsed = SessionTopDockReducer.tapOrb(
            .plan,
            current: .expanded(.plan),
            composerFocused: false,
        )
        #expect(expandedToCollapsed.next == .collapsed)

        // Tapping another orb from an expanded card peeks the new fact.
        let expandedToOther = SessionTopDockReducer.tapOrb(
            .git,
            current: .expanded(.plan),
            composerFocused: false,
        )
        #expect(expandedToOther.next == .peek(.git))

        #expect(SessionTopDockReducer.dismiss(current: .expanded(.goal)) == .collapsed)
        #expect(SessionTopDockReducer.dismiss(current: .peek(.git)) == .collapsed)

        #expect(SessionTopDockPresentation.collapsed.activeKind == nil)
        #expect(!SessionTopDockPresentation.collapsed.isExpanded)
        #expect(SessionTopDockPresentation.peek(.goal).isPeek)
        #expect(SessionTopDockPresentation.expanded(.goal).isExpanded)
        #expect(SessionTopOrbKind.git.glassID == "session.top.orb.git")
    }

    @Test("arriving interactions expand at rest and tuck into the pill while typing")
    func interactionsArrivalAndFocus() {
        #expect(
            SessionTopDockReducer.onInteractionsArrived(
                current: .collapsed,
                composerFocused: false,
            ) == .expanded(.interactions),
        )
        #expect(
            SessionTopDockReducer.onInteractionsArrived(
                current: .collapsed,
                composerFocused: true,
            ) == .peek(.interactions),
        )

        // Tapping the composer tucks an open approval card into its pill.
        #expect(
            SessionTopDockReducer.onComposerFocusChanged(
                focused: true,
                current: .expanded(.interactions),
                hasInteractions: true,
            ) == .peek(.interactions),
        )
        // Focus moving does not touch any other state.
        #expect(
            SessionTopDockReducer.onComposerFocusChanged(
                focused: true,
                current: .expanded(.goal),
                hasInteractions: true,
            ) == .expanded(.goal),
        )
        #expect(
            SessionTopDockReducer.onComposerFocusChanged(
                focused: false,
                current: .expanded(.interactions),
                hasInteractions: true,
            ) == .expanded(.interactions),
        )

        // Tapping the tucked pill while focused dismisses the keyboard and
        // brings the full approval card back.
        let restore = SessionTopDockReducer.tapOrb(
            .interactions,
            current: .peek(.interactions),
            composerFocused: true,
        )
        #expect(restore.next == .expanded(.interactions))
        #expect(restore.dismissKeyboard)

        // Without focus, the same tap is an ordinary peek -> expanded move.
        let unfocused = SessionTopDockReducer.tapOrb(
            .interactions,
            current: .peek(.interactions),
            composerFocused: false,
        )
        #expect(unfocused.next == .expanded(.interactions))
        #expect(!unfocused.dismissKeyboard)
    }

    @Test("reconcile collapses only when the active orb disappears")
    func reconcileDropsMissingOrb() {
        #expect(
            SessionTopDockReducer.reconcile(
                current: .expanded(.git),
                visibleKinds: [.goal, .plan],
            ) == .collapsed,
        )
        #expect(
            SessionTopDockReducer.reconcile(
                current: .expanded(.git),
                visibleKinds: [.goal, .plan, .git],
            ) == .expanded(.git),
        )
        #expect(
            SessionTopDockReducer.reconcile(
                current: .collapsed,
                visibleKinds: [],
            ) == .collapsed,
        )
    }

    // MARK: - Source contracts

    @Test("Apple Design bottom stack keeps only the palette hint, held prompt and composer")
    func appleBottomStackSourceContract() throws {
        let source = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift",
        )
        let appleStart = try #require(source.range(of: "private func appleBottomStack"))
        let classicStart = try #require(source.range(of: "private func classicBottomStack"))
        let nextHelper = try #require(source.range(of: "private func jumpToLatestChrome"))
        #expect(appleStart.lowerBound < nextHelper.lowerBound)
        #expect(classicStart.lowerBound < appleStart.lowerBound)
        let apple = String(source[appleStart.lowerBound..<nextHelper.lowerBound])
        #expect(apple.contains("jumpToLatestChrome"))
        #expect(source.contains("JumpToLatestChrome("))
        #expect(apple.contains("CommandPaletteHint"))
        #expect(apple.contains("PendingPromptBar"))
        #expect(apple.contains("bottomComposer"))
        #expect(!apple.contains("InteractionsDock"))
        #expect(!apple.contains("ComposerStatusRow"))
        #expect(!apple.contains("ComposerOnDeviceNote"))
        #expect(!apple.contains("WorkspaceGitCapsule"))
        #expect(!apple.contains("ReceiptCapsule"))
        #expect(!apple.contains("GoalEditingCapsule"))

        let classic = String(source[classicStart.lowerBound..<appleStart.lowerBound])
        #expect(classic.contains("jumpToLatestChrome"))
        #expect(classic.contains("InteractionsDock"))
        #expect(classic.contains("ComposerStatusRow"))
        #expect(classic.contains("PendingPromptBar"))
        #expect(classic.contains("ComposerOnDeviceNote"))

        let statusRow = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Composer/ComposerStatusRow.swift",
        )
        #expect(statusRow.contains("WorkspaceGitCapsule"))
        #expect(statusRow.contains("ReceiptCapsule"))
        #expect(statusRow.contains("GoalEditingCapsule"))
    }

    @Test("the goal orb mounts TimelineView only while peeking, never collapsed")
    func goalTimelineOnlyWhilePeeking() throws {
        let dock = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionTopStatusDock.swift",
        )
        let orbStart = try #require(dock.range(of: "private var goalOrb"))
        let planOrb = try #require(dock.range(of: "private var planOrb"))
        let orb = String(dock[orbStart.lowerBound..<planOrb.lowerBound])
        #expect(!orb.contains("TimelineView"))

        let peekStart = try #require(dock.range(of: "private var goalPeek"))
        let peekEnd = try #require(dock.range(of: "private func goalPeekButton"))
        let peek = String(dock[peekStart.lowerBound..<peekEnd.lowerBound])
        #expect(peek.contains("TimelineView(.periodic"))
        #expect(dock.contains("effective == .collapsed"))
    }

    // MARK: - Env-gated 3x visual audit

    @Test("env-gated dark-mode 3x visual audit renders the dock and diff sheet")
    func renderTopDockAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_TOPDOCK_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }
        let output = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let world = try TopDockAuditWorld()
        let scenes: [(String, AnyView, CGSize)] = [
            ("01-orbs-collapsed.png", AnyView(world.scene(presentation: .collapsed)), CGSize(width: 390, height: 180)),
            ("02-peek-git.png", AnyView(world.scene(presentation: .peek(.git))), CGSize(width: 390, height: 180)),
            (
                "03-peek-plan-and-transient.png",
                AnyView(world.scene(
                    presentation: .peek(.plan),
                    notice: .receipt(ComposerReceipt(text: "已复制", allowed: true)),
                )),
                CGSize(width: 390, height: 220),
            ),
            (
                "04-expanded-git-unlocked.png",
                AnyView(world.scene(presentation: .expanded(.git))),
                CGSize(width: 390, height: 420),
            ),
            (
                "05-expanded-git-locked.png",
                AnyView(world.scene(presentation: .expanded(.git), unlocked: false)),
                CGSize(width: 390, height: 340),
            ),
            ("06-diff-sheet.png", AnyView(world.diffSheetScene()), CGSize(width: 390, height: 700)),
        ]

        let scale: CGFloat = 3
        for (fileName, view, size) in scenes {
            try await writeAuditPNG(view, size: size, scale: scale, to: output.appendingPathComponent(fileName))
            #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent(fileName).path))
        }
    }

    private func writeAuditPNG<V: View>(
        _ view: V,
        size: CGSize,
        scale: CGFloat,
        to url: URL,
    ) async throws {
        let content = view
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.dynamicTypeSize, .large)
            .environment(\.displayScale, scale)
            .transaction { transaction in
                transaction.disablesAnimations = true
                transaction.animation = nil
            }
        let controller = UIHostingController(rootView: content)
        controller.overrideUserInterfaceStyle = .dark
        controller.view.backgroundColor = .clear
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(150))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            throw AppSourceContract.ContractFailure(
                description: "Could not encode audit PNG \(url.lastPathComponent)",
            )
        }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Audit fixtures

@MainActor
private struct TopDockAuditWorld {
    let goal: SessionGoal
    let plan: SessionPlan
    let git: WorkspaceGitStatus
    let detail: WorkspaceGitDetail
    let entries: [WorkspaceGitFileEntry]

    init() throws {
        let now = Date()
        goal = SessionGoal(
            id: "fixture-goal",
            revision: 1,
            objective: "Finish the top status dock and keep the composer calm.",
            phase: .active,
            createdAt: now.addingTimeInterval(-1500),
            updatedAt: now,
        )
        plan = SessionPlan(steps: [
            SessionPlanStep(id: 0, content: "Read the protocol", status: .completed),
            SessionPlanStep(id: 1, content: "Build the dock orbs", status: .completed),
            SessionPlanStep(id: 2, content: "Wire Git detail", status: .inProgress),
            SessionPlanStep(id: 3, content: "Verify on device", status: .pending),
            SessionPlanStep(id: 4, content: "Polish localization", status: .pending),
        ])
        git = WorkspaceGitStatus(files: 12, additions: 340, deletions: 88)
        entries = [
            WorkspaceGitFileEntry(
                path: "Sources/App/SessionTopStatusDock.swift",
                status: .modified,
                additions: 212,
                deletions: 44,
            ),
            WorkspaceGitFileEntry(
                path: "MizarKit/Sources/MizarKit/WorkspaceGit.swift",
                status: .added,
                additions: 128,
                deletions: 32,
            ),
            WorkspaceGitFileEntry(
                path: "docs/session-notes/top-dock.md",
                status: .untracked,
            ),
            WorkspaceGitFileEntry(
                path: "assets/dock-preview.png",
                status: .untracked,
                isBinary: true,
            ),
        ]
        detail = WorkspaceGitDetail(
            branch: "main",
            detached: false,
            head: "447f6cc",
            files: 12,
            additions: 340,
            deletions: 88,
            truncated: false,
            entries: entries,
        )
    }

    func scene(
        presentation: SessionTopDockPresentation,
        notice: SessionTopTransientNotice? = nil,
        unlocked: Bool = true,
    ) -> some View {
        let shownGoal = goal
        let model = AppModel(conversations: InMemoryConversationCache())
        return ZStack(alignment: .top) {
            Color(red: 0.05, green: 0.055, blue: 0.07)
                .ignoresSafeArea()
            SessionTopStatusDock(
                goal: shownGoal,
                plan: plan,
                interactionsCount: 1,
                workspaceGit: git,
                workspaceGitDetail: unlocked ? detail : nil,
                workspaceGitUnlocked: unlocked,
                transientNotice: notice,
                presentation: presentation,
                maxCardHeight: 360,
                onOpenGitPaywall: {},
                goalCard: {
                    SessionGoalCard(
                        goal: shownGoal,
                        now: .now,
                        notice: nil,
                        onEdit: {},
                        onPause: {},
                        onResume: {},
                        onDelete: {},
                    )
                },
                planCard: {
                    SessionPlanCard(plan: plan)
                },
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .environment(model)
    }

    func diffSheetScene() -> some View {
        let entry = entries[0]
        let patch = """
        diff --git a/Sources/App/SessionTopStatusDock.swift b/Sources/App/SessionTopStatusDock.swift
        index 447f6cc..91c2d10 100644
        --- a/Sources/App/SessionTopStatusDock.swift
        +++ b/Sources/App/SessionTopStatusDock.swift
        @@ -1,8 +1,9 @@
         import Foundation
         import SwiftUI
         import MizarKit
        +import UIKit

         enum SessionTopDockPresentation {
             case collapsed
             case peek(SessionTopOrbKind)
        @@ -42,6 +43,8 @@ enum SessionTopDockReducer {
             static func dismiss(current: SessionTopDockPresentation) -> SessionTopDockPresentation {
        -        current
        +        .collapsed
             }

        +    static func reconcile(current: SessionTopDockPresentation) -> SessionTopDockPresentation {
        +        current
        +    }
         }
        """
        let diff = WorkspaceGitFileDiff(
            path: entry.path,
            status: .modified,
            additions: 5,
            deletions: 1,
            truncated: false,
            patch: patch,
        )
        let model = AppModel(conversations: InMemoryConversationCache())
        return WorkspaceGitDiffSheet(
            entry: entry,
            diff: diff,
            loading: false,
            errorMessage: nil,
            onReload: {},
            onCopyPath: {},
            onDismiss: {},
        )
        .environment(model)
        .background(Color(red: 0.05, green: 0.055, blue: 0.07))
    }
}
