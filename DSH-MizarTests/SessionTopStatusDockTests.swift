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

    @Test("a delegated session peeks the remote orb once, and an approval card wins")
    func remoteDelegationPeeksOnce() {
        let first = SessionTopDockReducer.defaultRemotePresentation(
            current: .collapsed,
            hasProvenance: true,
            alreadyConsumed: false,
            interactionsExpanded: false,
        )
        #expect(first.next == .peek(.remoteDelegation))
        #expect(first.consumed)

        let again = SessionTopDockReducer.defaultRemotePresentation(
            current: .collapsed,
            hasProvenance: true,
            alreadyConsumed: true,
            interactionsExpanded: false,
        )
        #expect(again.next == .collapsed)
        #expect(again.consumed)

        let blocked = SessionTopDockReducer.defaultRemotePresentation(
            current: .expanded(.interactions),
            hasProvenance: true,
            alreadyConsumed: false,
            interactionsExpanded: true,
        )
        #expect(blocked.next == .expanded(.interactions))
        #expect(!blocked.consumed)

        let absent = SessionTopDockReducer.defaultRemotePresentation(
            current: .peek(.goal),
            hasProvenance: false,
            alreadyConsumed: false,
            interactionsExpanded: false,
        )
        #expect(absent.next == .peek(.goal))
        #expect(!absent.consumed)
    }

    @Test("the remote orb excludes the others, and reconcile drops it when it leaves")
    func remoteDelegationMutualExclusion() {
        let fromGoal = SessionTopDockReducer.tapOrb(
            .remoteDelegation,
            current: .peek(.goal),
            composerFocused: false,
        )
        #expect(fromGoal.next == .peek(.remoteDelegation))

        let openCard = SessionTopDockReducer.tapOrb(
            .remoteDelegation,
            current: .peek(.remoteDelegation),
            composerFocused: false,
        )
        #expect(openCard.next == .expanded(.remoteDelegation))

        let fromCard = SessionTopDockReducer.tapOrb(
            .goal,
            current: .expanded(.remoteDelegation),
            composerFocused: false,
        )
        #expect(fromCard.next == .peek(.goal))

        #expect(SessionTopDockReducer.dismiss(current: .peek(.remoteDelegation)) == .collapsed)
        #expect(SessionTopDockReducer.dismiss(current: .expanded(.remoteDelegation)) == .collapsed)

        #expect(
            SessionTopDockReducer.reconcile(
                current: .peek(.remoteDelegation),
                visibleKinds: [.goal, .plan],
            ) == .collapsed,
        )
        #expect(
            SessionTopDockReducer.reconcile(
                current: .expanded(.remoteDelegation),
                visibleKinds: [.goal, .remoteDelegation],
            ) == .expanded(.remoteDelegation),
        )
        #expect(SessionTopOrbKind.remoteDelegation.glassID == "session.top.orb.remoteDelegation")
    }

    @Test("subagents and background tasks accordion, and only one orb is open")
    func censusOrbAccordion() {
        for kind in [SessionTopOrbKind.subagents, .backgroundTasks] {
            let toPeek = SessionTopDockReducer.tapOrb(
                kind,
                current: .collapsed,
                composerFocused: false,
            )
            #expect(toPeek.next == .peek(kind))
            #expect(!toPeek.dismissKeyboard)

            let toExpanded = SessionTopDockReducer.tapOrb(
                kind,
                current: toPeek.next,
                composerFocused: false,
            )
            #expect(toExpanded.next == .expanded(kind))

            let toCollapsed = SessionTopDockReducer.tapOrb(
                kind,
                current: toExpanded.next,
                composerFocused: false,
            )
            #expect(toCollapsed.next == .collapsed)
        }

        // A peek of one census replaces the other. An expanded card of either
        // yields to a different orb instead of staying open beside it.
        let switchPeek = SessionTopDockReducer.tapOrb(
            .backgroundTasks,
            current: .peek(.subagents),
            composerFocused: false,
        )
        #expect(switchPeek.next == .peek(.backgroundTasks))

        let fromGoal = SessionTopDockReducer.tapOrb(
            .subagents,
            current: .expanded(.goal),
            composerFocused: false,
        )
        #expect(fromGoal.next == .peek(.subagents))

        let fromTasks = SessionTopDockReducer.tapOrb(
            .git,
            current: .expanded(.backgroundTasks),
            composerFocused: false,
        )
        #expect(fromTasks.next == .peek(.git))

        let backToTasks = SessionTopDockReducer.tapOrb(
            .subagents,
            current: .peek(.plan),
            composerFocused: false,
        )
        #expect(backToTasks.next == .peek(.subagents))
    }

    @Test("a finished census stays, and a zero count hides the orb and the capsule")
    func censusStaysWhenNothingIsRunning() {
        // Running is not an input. A count above zero keeps the fact after
        // the last child or task has finished.
        #expect(
            SessionTopDockVisibility.kinds(
                interactionsCount: 0,
                hasGoal: false,
                hasPlan: false,
                hasGit: false,
                subagentsCount: 2,
                backgroundTasksCount: 0,
                hasRemote: false,
            ) == [.subagents],
        )
        #expect(
            SessionTopDockVisibility.kinds(
                interactionsCount: 0,
                hasGoal: false,
                hasPlan: false,
                hasGit: false,
                subagentsCount: 0,
                backgroundTasksCount: 3,
                hasRemote: false,
            ) == [.backgroundTasks],
        )
        #expect(
            SessionTopDockVisibility.classicCards(
                hasGoal: false,
                hasPlan: false,
                subagentsCount: 2,
                backgroundTasksCount: 0,
                hasRemote: false,
            ) == [.subagents],
        )
        #expect(
            SessionTopDockVisibility.classicCards(
                hasGoal: false,
                hasPlan: false,
                subagentsCount: 0,
                backgroundTasksCount: 3,
                hasRemote: false,
            ) == [.backgroundTasks],
        )

        #expect(
            SessionTopDockVisibility.kinds(
                interactionsCount: 1,
                hasGoal: true,
                hasPlan: true,
                hasGit: true,
                subagentsCount: 1,
                backgroundTasksCount: 1,
                hasRemote: true,
            ) == [
                .interactions, .goal, .plan, .git, .subagents, .backgroundTasks, .remoteDelegation,
            ],
        )
        #expect(
            SessionTopDockVisibility.classicCards(
                hasGoal: true,
                hasPlan: true,
                subagentsCount: 1,
                backgroundTasksCount: 1,
                hasRemote: true,
            ) == [.goal, .plan, .subagents, .backgroundTasks, .remoteDelegation],
        )

        #expect(
            SessionTopDockVisibility.kinds(
                interactionsCount: 0,
                hasGoal: false,
                hasPlan: false,
                hasGit: false,
                subagentsCount: 0,
                backgroundTasksCount: 0,
                hasRemote: false,
            ).isEmpty,
        )
        #expect(
            SessionTopDockVisibility.classicCards(
                hasGoal: true,
                hasPlan: false,
                subagentsCount: 0,
                backgroundTasksCount: 0,
                hasRemote: false,
            ) == [.goal],
        )
    }

    @Test("census peek copy follows whether any of the count is still running")
    func censusPeekCopy() {
        #expect(
            SessionTopDockVisibility.subagentsPeek(running: 2, total: 5)
                == String(format: String(localized: "Subagents · %lld running"), 2),
        )
        #expect(
            SessionTopDockVisibility.subagentsPeek(running: 0, total: 5)
                == String(format: String(localized: "Subagents · %lld done"), 5),
        )
        #expect(
            SessionTopDockVisibility.backgroundTasksPeek(running: 1, total: 4)
                == String(format: String(localized: "Tasks · %lld running"), 1),
        )
        #expect(
            SessionTopDockVisibility.backgroundTasksPeek(running: 0, total: 4)
                == String(format: String(localized: "Tasks · %lld done"), 4),
        )
    }

    @Test("the side plane is turns, files, and session info")
    func sidePlaneHasThreePages() {
        #expect(SidePlanePage.allCases == [.turns, .files, .sessionInfo])
        #expect(SidePlanePage.turns.rawValue == 0)
        #expect(SidePlanePage.files.rawValue == 1)
        #expect(SidePlanePage.sessionInfo.rawValue == 2)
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
        let elapsedStart = try #require(dock.range(of: "private func goalElapsedView"))
        let elapsedEnd = try #require(dock.range(of: "private var gitOrbDetail"))
        let elapsed = String(dock[elapsedStart.lowerBound..<elapsedEnd.lowerBound])
        #expect(elapsed.contains("if isPeeking && goal.phase == .active"))
        #expect(elapsed.contains("TimelineView(.periodic(from: .now, by: 1))"))
        #expect(elapsed.contains("goal.phase == .active ? .now : goal.updatedAt"))
        #expect(elapsed.contains("from: goal.createdAt"))
        #expect(dock.components(separatedBy: "TimelineView(.periodic").count - 1 == 1)
    }

    // MARK: - Dock layout geometry

    private struct MorphProbe: View {
        let progress: CGFloat
        let detailWidth: CGFloat

        var body: some View {
            TopDockMorphPillLayout(progress: progress) {
                Color.red.frame(width: 18, height: 36)
                Color.green.frame(width: detailWidth, height: 36)
            }
        }
    }

    private struct OrbRowProbe: View {
        let progress: CGFloat

        var body: some View {
            TopDockOrbRowLayout(spacing: 8, orbSize: 36) {
                Color.red.frame(width: 36, height: 36)
                TopDockMorphPillLayout(progress: progress) {
                    Color.red.frame(width: 18, height: 36)
                    Color.green.frame(width: 120, height: 36)
                }
                Color.blue.frame(width: 36, height: 36)
            }
        }
    }

    private final class DetailPlacementBox: @unchecked Sendable {
        var placedWidth: CGFloat = 0
        var proposalWidth: CGFloat = 0
    }

    private struct RecordingDetailLayout: Layout {
        let box: DetailPlacementBox

        func sizeThatFits(
            proposal: ProposedViewSize,
            subviews: Subviews,
            cache: inout (),
        ) -> CGSize {
            guard let first = subviews.first else { return .zero }
            return first.sizeThatFits(proposal)
        }

        func placeSubviews(
            in bounds: CGRect,
            proposal: ProposedViewSize,
            subviews: Subviews,
            cache: inout (),
        ) {
            box.placedWidth = bounds.width
            box.proposalWidth = proposal.width ?? -1
            for subview in subviews {
                subview.place(
                    at: bounds.origin,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
                )
            }
        }
    }

    private struct DetailPlacementProbe: View {
        let box: DetailPlacementBox

        var body: some View {
            TopDockMorphPillLayout(progress: 0.5, maxExpandedWidth: 226) {
                Color.red.frame(width: 18, height: 36)
                RecordingDetailLayout(box: box) {
                    Color.green.frame(width: 120, height: 36)
                }
            }
        }
    }

    private func measure<V: View>(_ view: V, width: CGFloat, height: CGFloat = 36) -> CGSize {
        let controller = UIHostingController(rootView: view)
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        return controller.sizeThatFits(in: CGSize(width: width, height: height))
    }

    @Test("TopDockMorphPillLayout grows monotonically from a 36pt circle to the full capsule")
    func morphPillLayoutGeometry() {
        let collapsed = measure(MorphProbe(progress: 0, detailWidth: 120), width: 260)
        let mid = measure(MorphProbe(progress: 0.5, detailWidth: 120), width: 260)
        let expanded = measure(MorphProbe(progress: 1, detailWidth: 120), width: 260)

        #expect(abs(collapsed.width - 36) < 0.5)
        #expect(abs(collapsed.height - 36) < 0.5)
        #expect(mid.width > collapsed.width)
        #expect(mid.width < expanded.width)
        #expect(abs(mid.width - 100) < 0.5)
        // 10 leading + 18 icon + 5 gap + 120 detail + 11 trailing
        #expect(abs(expanded.width - 164) < 0.5)
        #expect(expanded.width <= 260)

        let narrowCollapsed = measure(MorphProbe(progress: 0, detailWidth: 120), width: 100)
        let narrowExpanded = measure(MorphProbe(progress: 1, detailWidth: 120), width: 100)
        #expect(abs(narrowCollapsed.width - 36) < 0.5)
        #expect(abs(narrowExpanded.width - 100) < 0.5)
        #expect(narrowExpanded.width <= 100)
    }

    @Test("TopDockOrbRowLayout reports a tight cluster width and widens as the active pill grows")
    func orbRowLayoutPushesSiblings() {
        let collapsed = measure(OrbRowProbe(progress: 0), width: 300)
        let mid = measure(OrbRowProbe(progress: 0.5), width: 300)
        let expanded = measure(OrbRowProbe(progress: 1), width: 300)

        // 36 + 36 + 36 + two 8pt gaps
        #expect(abs(collapsed.width - 124) < 0.5)
        // 36 + 100 + 36 + 16
        #expect(abs(mid.width - 188) < 0.5)
        // 36 + 164 + 36 + 16
        #expect(abs(expanded.width - 252) < 0.5)
        #expect(abs(expanded.width - collapsed.width - 128) < 0.5)
        #expect(expanded.height <= 36.5)

        // On a narrow proposal the active pill is capped so all three orbs still fit.
        let narrow = measure(OrbRowProbe(progress: 1), width: 200)
        #expect(abs(narrow.width - 200) < 0.5)
        #expect(narrow.width <= 200)
    }

    @Test("TopDockMorphPillLayout keeps detail at its full width while bounds are mid-morph")
    func morphPillDetailKeepsFullWidthMidFlight() async throws {
        let box = DetailPlacementBox()
        let controller = UIHostingController(rootView: DetailPlacementProbe(box: box))
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        controller.view.frame = CGRect(x: 0, y: 0, width: 226, height: 36)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 226, height: 36))
        }
        window.frame = CGRect(x: 0, y: 0, width: 226, height: 36)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let fitted = controller.sizeThatFits(in: CGSize(width: 226, height: 36))
        // 36 + (164 - 36) * 0.5 = 100pt bounds mid-flight.
        #expect(abs(fitted.width - 100) < 0.5)

        try await Task.sleep(for: .milliseconds(50))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        #expect(abs(box.placedWidth - 120) < 0.5)
        #expect(abs(box.proposalWidth - 120) < 0.5)
    }

    @Test("dock uses one persistent morph pill, a non-observed rect box, and no structural peek swap")
    func dockMorphSourceContract() throws {
        let dock = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionTopStatusDock.swift",
        )
        #expect(dock.contains("struct TopDockMorphPill"))
        #expect(dock.contains("TopDockMorphPill("))
        #expect(dock.contains("final class TopDockRectBox"))
        #expect(dock.contains("@State private var interactiveRectBox = TopDockRectBox()"))
        #expect(dock.contains("interactiveRectBox.excludedRect(for: effective)"))
        #expect(!dock.contains("interactiveRectBox.rect"))
        #expect(!dock.contains("@State private var interactiveRect ="))
        #expect(!dock.contains("excludedLocalRectProvider: { interactiveRect }"))
        #expect(!dock.contains("if effective == .peek(kind)"))
        #expect(!dock.contains("private func orbSlot"))
        #expect(!dock.contains("private func peekSlot"))
        #expect(dock.contains("TopDockOrbRowLayout(spacing: 8)"))
        #expect(dock.contains("if !effective.isExpanded"))
        #expect(dock.contains("maxExpandedWidth: maxExpandedPillWidth"))
        #expect(dock.contains(".transaction(value: effective)"))
        #expect(dock.contains("maxCardHeight: maxGitCardHeight"))
        #expect(dock.contains("static func animation("))
        #expect(dock.contains("SessionTopDockAnimation.pick(from: from, to: to)"))
    }

    @Test("session routes dock changes through one spring and layers expanded dock above composer")
    func sessionDockMotionAndLayeringContract() throws {
        let session = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift",
        )
        #expect(session.contains("private func setTopDockPresentation("))
        #expect(session.contains("SessionTopDockAnimation.pick("))
        #expect(session.contains("withMizarAnimation(spring)"))
        #expect(session.contains("topDockMaxGitCardHeight: topDockMaxGitCardHeight"))
        #expect(session.contains("private var topDockMaxGitCardHeight: CGFloat"))
        #expect(session.contains("topDockPresentation.isExpanded ? 20 : 10"))
        #expect(session.contains("appleBridge.openCard != nil ? 20 : 10"))
        let directAssignments = session
            .split(separator: "\n")
            .filter { $0.contains("topDockPresentation = ") }
        #expect(directAssignments.count == 2)
        let appleOverlay = try #require(session.range(of: "AppleComposerOverlay(bridge: appleBridge)"))
        let drawer = try #require(session.range(of: "ModelDrawer("))
        #expect(appleOverlay.lowerBound < drawer.lowerBound)
    }

    // MARK: - Expanded card hit testing

    @Test("expanded exclusion rect never falls back to the outgoing peek orb row")
    func expandedExclusionIgnoresStalePeekRect() {
        let box = TopDockRectBox()
        let peek = CGRect(x: 100, y: 0, width: 160, height: 36)
        box.updatePeekRect(peek, presentation: .peek(.git))
        #expect(box.excludedRect(for: .peek(.git)) == peek)

        // The card has not reported geometry yet. The 36pt peek frame must
        // not stand in for it, or every touch below the orb row dismisses.
        box.clearExpandedIfNeeded(for: .expanded(.git))
        #expect(box.excludedRect(for: .expanded(.git)) == .zero)

        let expanded = CGRect(x: 0, y: 0, width: 361, height: 620)
        box.updateExpandedRect(expanded, kind: .git)
        #expect(box.excludedRect(for: .expanded(.git)) == expanded)

        // The orb row is still mounted for its removal transition and reports
        // the old 36pt frame against the already-expanded presentation.
        box.updatePeekRect(peek, presentation: .expanded(.git))
        #expect(box.excludedRect(for: .expanded(.git)) == expanded)
        box.updatePeekRect(CGRect(x: 4, y: 4, width: 36, height: 36), presentation: .expanded(.git))
        #expect(box.excludedRect(for: .peek(.git)) == peek)
        #expect(box.excludedRect(for: .expanded(.git)) == expanded)

        box.clearExpandedIfNeeded(for: .expanded(.plan))
        #expect(box.excludedRect(for: .expanded(.plan)) == .zero)

        box.clearExpandedIfNeeded(for: .collapsed)
        #expect(box.excludedRect(for: .collapsed) == .zero)
    }

    @Test("expanded git card hit-tests inside the card and the conversation scroll view outside it")
    func expandedGitCardOwnsInsideHits() async throws {
        let entries = (0..<30).map { index in
            WorkspaceGitFileEntry(
                path: "Sources/Feature/File\(index).swift",
                status: .modified,
                additions: 10 + index,
                deletions: index,
            )
        }
        let additions = entries.reduce(0) { $0 + $1.additions }
        let deletions = entries.reduce(0) { $0 + $1.deletions }
        let git = WorkspaceGitStatus(files: entries.count, additions: additions, deletions: deletions)
        let detail = WorkspaceGitDetail(
            branch: "main",
            head: "447f6cc",
            files: entries.count,
            additions: additions,
            deletions: deletions,
            entries: entries,
        )
        let dismissals = HitDismissalBox()
        let size = CGSize(width: 393, height: 852)
        let root = ScrollView {
            Color(white: 0.15)
                .frame(height: 2400)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            SessionTopStatusDock(
                workspaceGit: git,
                workspaceGitDetail: detail,
                presentation: .expanded(.git),
                maxGitCardHeight: 540,
                onDismiss: { dismissals.count += 1 },
                goalCard: { EmptyView() },
                planCard: { EmptyView() },
            )
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .transaction { transaction in
            transaction.disablesAnimations = true
            transaction.animation = nil
        }

        let controller = UIHostingController(rootView: root)
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .black
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        var conversation: UIScrollView?
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(40))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            window.layoutIfNeeded()
            conversation = scrollViews(in: window)
                .filter { $0.bounds.height >= 800 }
                .max(by: { $0.bounds.height < $1.bounds.height })
            if conversation != nil { break }
        }
        let conversationScroll = try #require(
            conversation,
            "no full-screen conversation UIScrollView; found \(scrollViews(in: window).map { "\(type(of: $0)) \($0.bounds.height)" })",
        )

        func describe(_ view: UIView?) -> String {
            guard let view else { return "nil" }
            var names: [String] = []
            var current: UIView? = view
            var depth = 0
            while let node = current, depth < 8 {
                names.append("\(type(of: node))")
                current = node.superview
                depth += 1
            }
            return names.joined(separator: " > ")
        }

        func hitsConversation(_ point: CGPoint) -> Bool {
            guard let hit = window.hitTest(point, with: nil) else { return false }
            return hit === conversationScroll || hit.isDescendant(of: conversationScroll)
        }

        let insideCard = [CGPoint(x: 196, y: 300), CGPoint(x: 196, y: 460)]
        for point in insideCard {
            let hit = window.hitTest(point, with: nil)
            #expect(
                hit != nil && !hitsConversation(point),
                "\(point) fell through to the conversation scroll view via \(describe(hit))",
            )
        }

        let outside = CGPoint(x: 196, y: 760)
        let outsideHit = window.hitTest(outside, with: nil)
        #expect(
            hitsConversation(outside),
            "\(outside) should hit the conversation scroll view, hit \(describe(outsideHit))",
        )
        #expect(dismissals.count == 0)
    }

    @Test("expanded card installs a hit shield and keeps peek geometry off the card rect")
    func expandedCardHitShieldSourceContract() throws {
        let dock = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionTopStatusDock.swift",
        )
        #expect(dock.contains("struct TopDockCardHitShield"))
        #expect(dock.contains("view.backgroundColor = .clear"))
        #expect(dock.contains("view.isOpaque = false"))
        #expect(dock.contains("view.isUserInteractionEnabled = true"))
        #expect(dock.contains(".background { TopDockCardHitShield() }"))
        #expect(dock.contains(".contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))"))
        #expect(dock.contains("func updatePeekRect(_ rect: CGRect, presentation: SessionTopDockPresentation)"))
        #expect(dock.contains("guard !presentation.isExpanded else { return }"))
        #expect(dock.contains("func updateExpandedRect(_ rect: CGRect, kind: SessionTopOrbKind)"))
        #expect(dock.contains("func clearExpandedIfNeeded(for presentation: SessionTopDockPresentation)"))
        #expect(dock.contains("func excludedRect(for presentation: SessionTopDockPresentation) -> CGRect"))
        #expect(dock.contains("interactiveRectBox.updatePeekRect($0, presentation: effective)"))
        #expect(dock.contains("interactiveRectBox.updateExpandedRect($0, kind: kind)"))
        #expect(dock.contains("interactiveRectBox.clearExpandedIfNeeded(for: next)"))
        #expect(dock.contains("peekRect"))
        #expect(dock.contains("expandedRect"))

        let card = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionWorkspaceGitCard.swift",
        )
        #expect(card.contains(".contentShape(.rect)"))
        let fileList = try #require(card.range(of: "private func fileList"))
        let fileListTail = card[fileList.lowerBound...]
        let nextFunction = fileListTail.range(of: "\n    private func maxListHeight")
        let fileListSource = nextFunction.map { String(fileListTail[..<$0.lowerBound]) } ?? String(fileListTail)
        #expect(fileListSource.contains("AppleCardHeightCap(maxHeight: listCap)"))
        #expect(fileListSource.contains("ViewThatFits(in: .vertical)"))
        #expect(fileListSource.contains("VStack(spacing: 4)"))
        #expect(fileListSource.components(separatedBy: "LazyVStack(spacing: 4)").count - 1 == 2)
        let shapedStacks = fileListSource.components(separatedBy: ".contentShape(.rect)").count - 1
        #expect(shapedStacks == 3)
        #expect(fileListSource.components(separatedBy: ".frame(maxWidth: .infinity, alignment: .leading)").count - 1 == 3)
    }

    @MainActor
    private final class HitDismissalBox {
        var count = 0
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        if let scroll = view as? UIScrollView {
            found.append(scroll)
        }
        for child in view.subviews {
            found.append(contentsOf: scrollViews(in: child))
        }
        return found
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
        let scenes: [(String, AnyView, CGSize, UIUserInterfaceStyle)] = [
            ("01-orbs-collapsed.png", AnyView(world.scene(presentation: .collapsed)), CGSize(width: 390, height: 180), .dark),
            ("02-peek-git.png", AnyView(world.scene(presentation: .peek(.git))), CGSize(width: 390, height: 180), .dark),
            (
                "03-peek-plan-and-transient.png",
                AnyView(world.scene(
                    presentation: .peek(.plan),
                    notice: .receipt(ComposerReceipt(text: "已复制", allowed: true)),
                )),
                CGSize(width: 390, height: 220),
                .dark,
            ),
            (
                "04-expanded-git-unlocked.png",
                AnyView(world.scene(presentation: .expanded(.git))),
                CGSize(width: 390, height: 420),
                .dark,
            ),
            (
                "05-expanded-git-locked.png",
                AnyView(world.scene(presentation: .expanded(.git), unlocked: false)),
                CGSize(width: 390, height: 340),
                .dark,
            ),
            ("06-diff-sheet.png", AnyView(world.diffSheetScene()), CGSize(width: 390, height: 700), .dark),
            (
                "07-expanded-git-tall-over-composer.png",
                AnyView(world.tallGitOverComposerScene()),
                CGSize(width: 390, height: 720),
                .dark,
            ),
            (
                "08-mid-morph-peek-push.png",
                AnyView(world.midMorphPeekPushScene()),
                CGSize(width: 390, height: 180),
                .dark,
            ),
            (
                "05-peek-remote-delegation-light.png",
                AnyView(world.remoteScene(presentation: .peek(.remoteDelegation), dark: false)),
                CGSize(width: 390, height: 180),
                .light,
            ),
            (
                "06-peek-remote-delegation-dark.png",
                AnyView(world.remoteScene(presentation: .peek(.remoteDelegation), dark: true)),
                CGSize(width: 390, height: 180),
                .dark,
            ),
            (
                "07-expanded-remote-card-dark.png",
                AnyView(world.remoteScene(presentation: .expanded(.remoteDelegation), dark: true)),
                CGSize(width: 390, height: 520),
                .dark,
            ),
            (
                "08-narrative-running-drawer-light.png",
                AnyView(world.narrativeScene(running: true, dark: false)),
                CGSize(width: 390, height: 460),
                .light,
            ),
            (
                "09-narrative-running-drawer-dark.png",
                AnyView(world.narrativeScene(running: true, dark: true)),
                CGSize(width: 390, height: 460),
                .dark,
            ),
            (
                "10-narrative-settled-summary-light.png",
                AnyView(world.narrativeScene(running: false, dark: false)),
                CGSize(width: 390, height: 280),
                .light,
            ),
            (
                "11-narrative-settled-summary-dark.png",
                AnyView(world.narrativeScene(running: false, dark: true)),
                CGSize(width: 390, height: 280),
                .dark,
            ),
        ]

        let scale: CGFloat = 3
        for (fileName, view, size, style) in scenes {
            try await writeAuditPNG(
                view,
                size: size,
                scale: scale,
                style: style,
                to: output.appendingPathComponent(fileName),
            )
            #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent(fileName).path))
        }
    }

    private func writeAuditPNG<V: View>(
        _ view: V,
        size: CGSize,
        scale: CGFloat,
        style: UIUserInterfaceStyle = .dark,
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
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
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
    let manyGit: WorkspaceGitStatus
    let manyDetail: WorkspaceGitDetail
    let manyEntries: [WorkspaceGitFileEntry]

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
        manyEntries = (0..<16).map { index in
            let status: WorkspaceGitFileStatus = switch index % 4 {
            case 0: .added
            case 1: .modified
            case 2: .deleted
            default: .untracked
            }
            return WorkspaceGitFileEntry(
                path: "Sources/Feature\(index + 1)/SessionTopStatusDock+Part\(index + 1).swift",
                status: status,
                additions: index % 3 == 2 ? 0 : 12 + index * 5,
                deletions: index % 4 == 3 ? 0 : 4 + index * 2,
            )
        }
        let manyAdditions = manyEntries.reduce(0) { $0 + $1.additions }
        let manyDeletions = manyEntries.reduce(0) { $0 + $1.deletions }
        manyGit = WorkspaceGitStatus(
            files: manyEntries.count,
            additions: manyAdditions,
            deletions: manyDeletions,
        )
        manyDetail = WorkspaceGitDetail(
            branch: "main",
            detached: false,
            head: "447f6cc",
            files: manyEntries.count,
            additions: manyAdditions,
            deletions: manyDeletions,
            truncated: false,
            entries: manyEntries,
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

    func tallGitOverComposerScene() -> some View {
        let shownGoal = goal
        let model = AppModel(conversations: InMemoryConversationCache())
        return ZStack(alignment: .top) {
            Color(red: 0.05, green: 0.055, blue: 0.07)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .frame(height: 52)
                        .overlay {
                            Text("Ask your agent…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 52, height: 52)
                        .overlay {
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            SessionTopStatusDock(
                goal: shownGoal,
                plan: plan,
                interactionsCount: 1,
                workspaceGit: manyGit,
                workspaceGitDetail: manyDetail,
                workspaceGitUnlocked: true,
                presentation: .expanded(.git),
                maxCardHeight: 360,
                maxGitCardHeight: 702,
                onDismiss: {},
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
            .padding(.top, 6)
        }
        .environment(model)
    }

    func midMorphPeekPushScene() -> some View {
        let model = AppModel(conversations: InMemoryConversationCache())
        return ZStack {
            Color(red: 0.05, green: 0.055, blue: 0.07)
                .ignoresSafeArea()
            VStack {
                TopDockOrbRowLayout(spacing: 8) {
                    auditOrb(symbol: "hand.raised.fill", color: Theme.waiting)
                    auditOrb(symbol: "target", color: Theme.accentText)
                    auditOrb(symbol: "list.bullet.rectangle", color: .secondary)
                    TopDockMorphPill(
                        progress: 0.5,
                        isPeeking: true,
                        reduceMotion: false,
                        maxExpandedWidth: 226,
                    ) { _ in
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 18, height: 36)
                    } detail: {
                        HStack(spacing: 5) {
                            Text(verbatim: String(format: String(localized: "%lld files"), 16))
                                .foregroundStyle(.primary)
                            Text(verbatim: "+340")
                                .foregroundStyle(Theme.running)
                            Text(verbatim: "−88")
                                .foregroundStyle(Theme.failed)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .environment(model)
    }

    func remoteScene(presentation: SessionTopDockPresentation, dark: Bool) -> some View {
        let model = AppModel(conversations: InMemoryConversationCache())
        let provenance = DelegationProvenance(
            delegationId: "del-audit",
            route: "lan",
            callerHostId: "host-studio",
            callerHostName: "Studio",
            callerEngine: "claude",
            callerSessionId: "sess-caller",
            callerTitle: "修顶部状态岛",
            promptPreview: "把远程委派的胶囊和详情卡画出来，并留一条回调用方的路。",
        )
        return ZStack(alignment: .top) {
            auditCanvas(dark: dark)
                .ignoresSafeArea()
            SessionTopStatusDock(
                presentation: presentation,
                maxCardHeight: 460,
                remoteProvenance: provenance,
                onReturnToCaller: {},
                goalCard: { EmptyView() },
                planCard: { EmptyView() },
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .environment(model)
        .environment(\.composerStyleOverride, .appleDesign)
    }

    func narrativeScene(running: Bool, dark: Bool) -> some View {
        let segment = running
            ? NarrativeSnapshotFixture.workingSegment()
            : NarrativeSnapshotFixture.settledSegment()
        return ZStack(alignment: .topLeading) {
            auditCanvas(dark: dark)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 8) {
                NarrativeProcessView(
                    segment: segment,
                    now: NarrativeSnapshotFixture.now,
                    startsExpanded: running,
                    initialExpandedGroups: running ? [NarrativeSnapshotFixture.groupID] : [],
                    drawerMaxHeight: running ? 320 : 240,
                )
                if !running {
                    StreamingAnswerView(
                        text: NarrativeSnapshotFixture.summary,
                        streaming: false,
                    )
                }
            }
            .padding(18)
        }
        .environment(\.composerStyleOverride, .appleDesign)
    }

    private func auditCanvas(dark: Bool) -> Color {
        dark
            ? Color(red: 0.05, green: 0.055, blue: 0.07)
            : Color(red: 0.95, green: 0.955, blue: 0.97)
    }

    private func auditOrb(symbol: String, color: Color) -> some View {
        TopDockMorphPill(
            progress: 0,
            isPeeking: false,
            reduceMotion: false,
        ) { _ in
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 18, height: 36)
        } detail: {
            EmptyView()
        }
    }
}
