//
//  SessionTopStatusRow.swift
//  DSH-Mizar
//
//  The two facts at the top of a desktop DSH session: what it is trying to do,
//  and how far along its plan is.
//
//  The row sits where the session's own chrome would be, and each capsule opens
//  the card behind it -- one card at a time, the same rule as the composer's
//  surfaces. The chips are glass while they are closed; the open one turns
//  solid so the card under it reads as the same object unfolded.
//

import SwiftUI
import MizarKit

/// Which card the top row has open.
enum SessionTopCard: Equatable {
    case goal
    case plan
    case subagents
    case backgroundTasks
    case remoteDelegation
}

/// The goal and plan capsules above the conversation.
struct SessionTopStatusRow: View {
    let goal: SessionGoal?
    let plan: SessionPlan?
    let openCard: SessionTopCard?
    /// Whether the row scrolls. Production does; a snapshot passes `false`
    /// because `ImageRenderer` cannot draw a `ScrollView`.
    var scrolls = true
    /// Set on a delegated sub-agent session. The capsule is the Classic peek:
    /// it stays visible, and it does not open the detail card by itself.
    var provenance: DelegationProvenance? = nil
    var subagentsCount: Int = 0
    var subagentsRunningCount: Int = 0
    var backgroundTasksCount: Int = 0
    var backgroundTasksRunningCount: Int = 0
    var backgroundTasksHasFailure: Bool = false
    var onReturnToCaller: () -> Void = {}
    let onToggle: (SessionTopCard) -> Void

    private enum Chip: Identifiable {
        case goal(SessionGoal)
        case plan(SessionPlan)
        case subagents
        case backgroundTasks
        case remote(DelegationProvenance)

        var id: String {
            switch self {
            case .goal: "session.goalChip"
            case .plan: "session.planChip"
            case .subagents: "session.subagentsChip"
            case .backgroundTasks: "session.backgroundTasksChip"
            case .remote: "session.remoteChip"
            }
        }
    }

    /// Goal, plan, the census capsules, then the remote capsule.
    private var chips: [Chip] {
        var chips: [Chip] = []
        if let goal { chips.append(.goal(goal)) }
        if let plan { chips.append(.plan(plan)) }
        if subagentsCount > 0 { chips.append(.subagents) }
        if backgroundTasksCount > 0 { chips.append(.backgroundTasks) }
        if let provenance { chips.append(.remote(provenance)) }
        return chips
    }

    var body: some View {
        CapsuleScrollRow(items: chips, scrolls: scrolls) { chip in
            switch chip {
            case .goal(let goal):
                GoalChip(goal: goal, isOpen: openCard == .goal) { onToggle(.goal) }
            case .plan(let plan):
                PlanChip(plan: plan, isOpen: openCard == .plan) { onToggle(.plan) }
            case .subagents:
                SubagentsChip(
                    count: subagentsCount,
                    running: subagentsRunningCount,
                    isOpen: openCard == .subagents,
                ) { onToggle(.subagents) }
            case .backgroundTasks:
                BackgroundTasksChip(
                    count: backgroundTasksCount,
                    running: backgroundTasksRunningCount,
                    hasFailure: backgroundTasksHasFailure,
                    isOpen: openCard == .backgroundTasks,
                ) { onToggle(.backgroundTasks) }
            case .remote(let provenance):
                RemoteDelegationChip(
                    provenance: provenance,
                    isOpen: openCard == .remoteDelegation,
                    onToggle: { onToggle(.remoteDelegation) },
                    onReturn: onReturnToCaller,
                )
            }
        }
        .accessibilityIdentifier("session.topRow")
    }
}

// MARK: - Chips

/// The goal, as one capsule: how it is going and for how long.
private struct GoalChip: View {
    let goal: SessionGoal
    let isOpen: Bool
    /// When false, the morph slot pours the glass. A second capsule under it
    /// would be a slab the glass could not grow out of.
    var suppliesOwnGlass = true
    let onTap: () -> Void

    var body: some View {
        if goal.phase == .active {
            // A running goal's clock is read off the same second tick as the
            // rest of the app, so the capsule moves on its own.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                button(elapsed: SessionGoalDuration.text(from: goal.createdAt, to: context.date))
            }
        } else {
            button(elapsed: SessionGoalDuration.text(from: goal.createdAt, to: goal.updatedAt))
        }
    }

    private func button(elapsed: String) -> some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOpen ? Color(.systemBackground) : phaseColor)
                Text(phaseLabel)
                Text(elapsed)
                    .monospacedDigit()
                    .foregroundStyle(isOpen ? Color(.systemBackground) : Color.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .modifier(TopChipSurface(selected: isOpen, suppliesOwnGlass: suppliesOwnGlass))
        }
        .buttonStyle(.plain)
        .animation(Motion.pick(.mizarSnappy), value: isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(phaseLabel), \(elapsed)"))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("session.goalChip")
    }

    private var phaseLabel: String {
        switch goal.phase {
        case .active: String(localized: "Goal in progress")
        case .paused: String(localized: "Goal paused")
        case .blocked: String(localized: "Goal blocked")
        case .complete: String(localized: "Goal complete")
        }
    }

    private var iconName: String {
        switch goal.phase {
        case .active: "target"
        case .paused: "pause.circle"
        case .blocked: "exclamationmark.triangle"
        case .complete: "checkmark.circle"
        }
    }

    private var phaseColor: Color {
        switch goal.phase {
        case .active: Theme.accentText
        case .paused: Color.secondary
        case .blocked: Theme.waiting
        case .complete: Theme.running
        }
    }
}

/// The plan, as one capsule: how many steps are done.
private struct PlanChip: View {
    let plan: SessionPlan
    let isOpen: Bool
    /// See ``GoalChip/suppliesOwnGlass``.
    var suppliesOwnGlass = true
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOpen ? Color(.systemBackground) : iconColor)
                Text(text)
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .modifier(TopChipSurface(selected: isOpen, suppliesOwnGlass: suppliesOwnGlass))
        }
        .buttonStyle(.plain)
        .animation(Motion.pick(.mizarSnappy), value: isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("session.planChip")
    }

    private var text: String {
        String(format: String(localized: "Plan %lld/%lld"), plan.completedCount, plan.steps.count)
    }

    private var iconColor: Color {
        plan.hasStepInProgress ? Theme.accentText : Color.secondary
    }
}

/// Subagents, as one capsule. A finished census stays, in secondary ink.
private struct SubagentsChip: View {
    let count: Int
    let running: Int
    let isOpen: Bool
    var suppliesOwnGlass = true
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "person.2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOpen ? Color(.systemBackground) : iconColor)
                Text(SessionTopDockVisibility.subagentsPeek(running: running, total: count))
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .modifier(TopChipSurface(selected: isOpen, suppliesOwnGlass: suppliesOwnGlass))
        }
        .buttonStyle(.plain)
        .animation(Motion.pick(.mizarSnappy), value: isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(SessionTopDockVisibility.subagentsPeek(running: running, total: count)))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("session.subagentsChip")
    }

    private var iconColor: Color {
        running > 0 ? Theme.accentText : Color.secondary
    }
}

/// Background tasks, as one capsule. A failure with nothing running is amber.
private struct BackgroundTasksChip: View {
    let count: Int
    let running: Int
    let hasFailure: Bool
    let isOpen: Bool
    var suppliesOwnGlass = true
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOpen ? Color(.systemBackground) : iconColor)
                Text(SessionTopDockVisibility.backgroundTasksPeek(running: running, total: count))
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .modifier(TopChipSurface(selected: isOpen, suppliesOwnGlass: suppliesOwnGlass))
        }
        .buttonStyle(.plain)
        .animation(Motion.pick(.mizarSnappy), value: isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(SessionTopDockVisibility.backgroundTasksPeek(running: running, total: count)))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("session.backgroundTasksChip")
    }

    private var iconColor: Color {
        if running > 0 { return Theme.accentText }
        if hasFailure { return Theme.waiting }
        return Color.secondary
    }
}

/// The Classic remote capsule. The words open the detail card; the arrow returns.
///
/// There is no peek state on Classic. This capsule is the always-visible
/// equivalent, and nothing here opens the card on appear.
private struct RemoteDelegationChip: View {
    let provenance: DelegationProvenance
    let isOpen: Bool
    let onToggle: () -> Void
    let onReturn: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isOpen ? Color(.systemBackground) : Theme.accentText)
                    Text(RemoteDelegationPortal.peekLine(provenance: provenance))
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("session.remoteChip")

            Button(action: onReturn) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 46, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Return to Caller Session"))
            .accessibilityIdentifier("session.remote.return")
        }
        .font(.subheadline.weight(.semibold))
        .modifier(TopChipSurface(selected: isOpen))
        .animation(Motion.pick(.mizarSnappy), value: isOpen)
    }
}

/// Glass while closed; the solid inverse while its card is open.
///
/// `suppliesOwnGlass` false is the morph slot: padding only, because the
/// shared `GlassEffectContainer` is what turns the capsule into the card.
private struct TopChipSurface: ViewModifier {
    let selected: Bool
    var suppliesOwnGlass = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if !suppliesOwnGlass {
            content
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .frame(minHeight: 38)
                .contentShape(.capsule)
        } else if selected {
            content
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .frame(minHeight: 38)
                .background(Color.primary, in: Capsule())
                .foregroundStyle(Color(.systemBackground))
        } else {
            content.composerStatusCapsule(interactive: true)
        }
    }
}

// MARK: - Duration

/// How long a goal has been (or was) running, in one string.
///
/// One function for the capsule and the card so the two cannot disagree, and
/// pure so the formatting can be tested without a clock.
enum SessionGoalDuration {
    /// - Parameter locale: the locale the words are drawn in. A parameter so a
    ///   test can pin it: the format follows the machine's own locale, and an
    ///   assertion that names "36 min, 40 sec" is only true in English.
    static func text(from start: Date, to end: Date, locale: Locale = .current) -> String {
        let seconds = Int(max(0, end.timeIntervalSince(start)))
        return Duration.seconds(seconds).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
                .locale(locale),
        )
    }
}

// MARK: - Apple Design morph

/// Goal and plan as one Liquid Glass control each.
///
/// A closed chip and its open card share a `glassEffectID` inside one
/// container, so the capsule grows into the card instead of being replaced by
/// a solid slab. Classic keeps ``SessionTopStatusRow`` and ``liquidCard``.
struct SessionGoalPlanChrome<GoalCard: View, PlanCard: View>: View {
    let goal: SessionGoal?
    let plan: SessionPlan?
    let openCard: SessionTopCard?
    let onToggle: (SessionTopCard) -> Void
    let onDismiss: () -> Void
    /// Stage 2 top dock state. `nil` keeps the legacy morph path used by
    /// snapshots and layout tests that instantiate the chrome directly.
    var topDockPresentation: SessionTopDockPresentation? = nil
    var workspaceGit: WorkspaceGitStatus? = nil
    var workspaceGitDetail: WorkspaceGitDetail? = nil
    var workspaceGitDetailLoading: Bool = false
    var workspaceGitDetailError: String? = nil
    var workspaceGitUnlocked: Bool = true
    var interactionsCount: Int = 0
    var interactionsSymbol: String = "hand.raised.fill"
    var isEditingGoal: Bool = false
    var transientNotice: SessionTopTransientNotice? = nil
    var topDockMaxCardHeight: CGFloat = 420
    var topDockMaxGitCardHeight: CGFloat = 620
    var onTapOrb: ((SessionTopOrbKind) -> Void)? = nil
    var onCancelGoalEdit: () -> Void = {}
    var onDismissTransient: () -> Void = {}
    var onRefreshGit: () -> Void = {}
    var onSelectGitFile: (WorkspaceGitFileEntry) -> Void = { _ in }
    var onCopyGitPath: (String) -> Void = { _ in }
    var onAskAboutGitFile: ((String) -> Void)? = nil
    var onOpenGitPaywall: () -> Void = {}
    var onInteractionsExpand: () -> Void = {}
    var onQuestionAnswered: (String) -> Void = { _ in }
    var onApprovalReceipt: ((ComposerReceipt) -> Void)? = nil
    var remoteProvenance: DelegationProvenance? = nil
    var onReturnToCaller: () -> Void = {}
    var subagentsCount: Int = 0
    var subagentsRunningCount: Int = 0
    var backgroundTasksCount: Int = 0
    var backgroundTasksRunningCount: Int = 0
    var backgroundTasksHasFailure: Bool = false
    @ViewBuilder var goalCard: () -> GoalCard
    @ViewBuilder var planCard: () -> PlanCard
    var subagentsCard: () -> AnyView = { AnyView(EmptyView()) }
    var backgroundTasksCard: () -> AnyView = { AnyView(EmptyView()) }

    @Namespace private var goalGlass
    @Namespace private var planGlass
    @State private var containerWidth: CGFloat = 0
    @State private var goalSize: CGSize = .zero
    @State private var planSize: CGSize = .zero

    private var goalID: String { "session.goal.morph" }
    private var planID: String { "session.plan.morph" }

    @ViewBuilder
    var body: some View {
        if let topDockPresentation {
            SessionTopStatusDock(
                goal: goal,
                plan: plan,
                isEditingGoal: isEditingGoal,
                interactionsCount: interactionsCount,
                interactionsSymbol: interactionsSymbol,
                subagentsCount: subagentsCount,
                subagentsRunningCount: subagentsRunningCount,
                backgroundTasksCount: backgroundTasksCount,
                backgroundTasksRunningCount: backgroundTasksRunningCount,
                backgroundTasksHasFailure: backgroundTasksHasFailure,
                workspaceGit: workspaceGit,
                workspaceGitDetail: workspaceGitDetail,
                workspaceGitDetailLoading: workspaceGitDetailLoading,
                workspaceGitDetailError: workspaceGitDetailError,
                workspaceGitUnlocked: workspaceGitUnlocked,
                transientNotice: transientNotice,
                presentation: topDockPresentation,
                maxCardHeight: topDockMaxCardHeight,
                maxGitCardHeight: topDockMaxGitCardHeight,
                onTapOrb: { kind in onTapOrb?(kind) },
                onDismiss: onDismiss,
                onCancelGoalEdit: onCancelGoalEdit,
                onDismissTransient: onDismissTransient,
                onRefreshGit: onRefreshGit,
                onSelectGitFile: onSelectGitFile,
                onCopyGitPath: onCopyGitPath,
                onAskAboutGitFile: onAskAboutGitFile,
                onOpenGitPaywall: onOpenGitPaywall,
                onInteractionsExpand: onInteractionsExpand,
                onQuestionAnswered: onQuestionAnswered,
                onApprovalReceipt: onApprovalReceipt,
                remoteProvenance: remoteProvenance,
                onReturnToCaller: onReturnToCaller,
                goalCard: goalCard,
                planCard: planCard,
                subagentsCard: subagentsCard,
                backgroundTasksCard: backgroundTasksCard,
            )
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            canvas
        }
        .scrollDisabled(openCard != nil)
        .scrollClipDisabled(openCard != nil)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            containerWidth = width
        }
        .animation(Motion.pick(openCard == nil ? .mizarMorphOut : .mizarMorphIn), value: openCard)
        .mizarFeedback(.impact(flexibility: .soft), trigger: openCard)
        .background {
            OutsideWindowTouchObserver(isActive: openCard != nil, onOutsideTouch: onDismiss)
        }
        .accessibilityAction(.escape) { onDismiss() }
        .accessibilityIdentifier("session.topRow")
    }

    private var canvas: some View {
        let gap: CGFloat = (goal != nil && plan != nil) ? 8 : 0
        let planX = openCard == nil ? goalSize.width + (goalSize.width > 0 ? gap : 0) : 0
        let planY = openCard == nil ? 0 : goalSize.height + gap
        let width = openCard == nil
            ? goalSize.width + (goalSize.width > 0 ? gap : 0) + planSize.width
            : max(containerWidth, 1)
        let height = openCard == nil
            ? max(goalSize.height, planSize.height)
            : goalSize.height + (plan != nil && goal != nil ? gap : 0) + (plan != nil ? planSize.height : 0)
        return ZStack(alignment: .topLeading) {
            if let goal {
                goalSlot(goal)
                    .fixedSize(horizontal: openCard != .goal, vertical: true)
                    .frame(width: openCard == .goal ? max(containerWidth, 1) : nil, alignment: .leading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { goalSize = $0 }
            }
            if let plan {
                planSlot(plan)
                    .fixedSize(horizontal: openCard != .plan, vertical: true)
                    .frame(width: openCard == .plan ? max(containerWidth, 1) : nil, alignment: .leading)
                    .offset(x: planX, y: planY)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { planSize = $0 }
            }
        }
        .frame(minWidth: max(width, 1), minHeight: max(height, 1), alignment: .topLeading)
        .padding(.vertical, 4)
    }

    private func goalSlot(_ goal: SessionGoal) -> some View {
        GlassEffectContainer(spacing: 0) {
            if openCard == .goal {
                goalCard()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(
                        .regular,
                        in: .rect(cornerRadius: ConversationAppleMetrics.goalCardRadius, style: .continuous),
                    )
                    .glassEffectID(goalID, in: goalGlass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityIdentifier("session.goalChip")
            } else {
                GoalChip(goal: goal, isOpen: false, suppliesOwnGlass: false) {
                    onToggle(.goal)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID(goalID, in: goalGlass)
                .glassEffectTransition(.matchedGeometry)
            }
        }
    }

    private func planSlot(_ plan: SessionPlan) -> some View {
        GlassEffectContainer(spacing: 0) {
            if openCard == .plan {
                planCard()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(
                        .regular,
                        in: .rect(cornerRadius: ConversationAppleMetrics.goalCardRadius, style: .continuous),
                    )
                    .glassEffectID(planID, in: planGlass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityIdentifier("session.planChip")
            } else {
                PlanChip(plan: plan, isOpen: false, suppliesOwnGlass: false) {
                    onToggle(.plan)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID(planID, in: planGlass)
                .glassEffectTransition(.matchedGeometry)
            }
        }
    }
}
