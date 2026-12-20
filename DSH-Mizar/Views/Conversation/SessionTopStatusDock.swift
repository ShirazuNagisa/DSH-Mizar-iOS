//
//  SessionTopStatusDock.swift
//  DSH-Mizar
//
//  Apple Design Stage 2: the centered Liquid Glass status dock above a
//  conversation. Four circular orbs -- pending requests, goal, plan and
//  working-tree changes -- grow symmetrically into peek capsules and then into
//  R=28 cards, one at a time. A transient notice pill sits directly below the
//  orb row so notices never steal room from the composer.
//

import SwiftUI
import MizarKit

// MARK: - State machine

/// One of the four status facts the top dock can carry.
enum SessionTopOrbKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case interactions
    case goal
    case plan
    case git

    var id: String { rawValue }
    var glassID: String { "session.top.orb.\(rawValue)" }
}

/// The dock is either collapsed to orbs, peeking one fact as a capsule, or
/// expanded into one fact's card.
enum SessionTopDockPresentation: Equatable, Sendable {
    case collapsed
    case peek(SessionTopOrbKind)
    case expanded(SessionTopOrbKind)

    var activeKind: SessionTopOrbKind? {
        switch self {
        case .collapsed: nil
        case .peek(let kind), .expanded(let kind): kind
        }
    }

    var isExpanded: Bool {
        if case .expanded = self { return true }
        return false
    }

    var isPeek: Bool {
        if case .peek = self { return true }
        return false
    }
}

/// Pure transitions for the top dock. Kept free of SwiftUI so the three-state
/// accordion can be tested without hosting a view.
enum SessionTopDockReducer {
    /// Tap on an orb or on its peek capsule.
    ///
    /// - Returns: the next presentation and whether the keyboard should be
    ///   dismissed (only for tapping a tucked `.interactions` pill while the
    ///   composer holds the keyboard).
    static func tapOrb(
        _ kind: SessionTopOrbKind,
        current: SessionTopDockPresentation,
        composerFocused: Bool,
    ) -> (next: SessionTopDockPresentation, dismissKeyboard: Bool) {
        switch current {
        case .collapsed:
            return (.peek(kind), false)
        case .peek(let open):
            guard open == kind else {
                // Mutually exclusive: the old peek closes as the new one opens.
                return (.peek(kind), false)
            }
            if kind == .interactions, composerFocused {
                return (.expanded(.interactions), true)
            }
            return (.expanded(kind), false)
        case .expanded(let open):
            return open == kind ? (.collapsed, false) : (.peek(kind), false)
        }
    }

    static func dismiss(current: SessionTopDockPresentation) -> SessionTopDockPresentation {
        .collapsed
    }

    /// A new interaction arrived. With the composer at rest the request card
    /// opens at once; while the operator is typing it waits in the tucked pill.
    static func onInteractionsArrived(
        current: SessionTopDockPresentation,
        composerFocused: Bool,
    ) -> SessionTopDockPresentation {
        composerFocused ? .peek(.interactions) : .expanded(.interactions)
    }

    /// Tapping the composer tucks an open approval card into its pill so the
    /// field has the room. Every other transition is left alone.
    static func onComposerFocusChanged(
        focused: Bool,
        current: SessionTopDockPresentation,
        hasInteractions: Bool,
    ) -> SessionTopDockPresentation {
        if focused, hasInteractions, current == .expanded(.interactions) {
            return .peek(.interactions)
        }
        return current
    }

    /// Drop an open state whose orb no longer exists.
    static func reconcile(
        current: SessionTopDockPresentation,
        visibleKinds: [SessionTopOrbKind],
    ) -> SessionTopDockPresentation {
        guard let active = current.activeKind else { return current }
        return visibleKinds.contains(active) ? current : .collapsed
    }
}

// MARK: - Transient notice

/// A momentary line directly under the orb row: a receipt, an on-device note or
/// an attachment refusal. It lives in the dock rather than above the composer so
/// it never changes the bottom stack's height.
enum SessionTopTransientNotice: Identifiable {
    case receipt(ComposerReceipt)
    case enhancingSlow(onCancel: () -> Void)
    case onDeviceNotice(String)
    case attachmentError(String)

    var id: String {
        switch self {
        case .receipt(let receipt): "receipt-\(receipt.id.uuidString)"
        case .enhancingSlow: "enhancingSlow"
        case .onDeviceNotice(let text): "notice-\(text)"
        case .attachmentError(let message): "error-\(message)"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .receipt: "composer.receipt"
        case .enhancingSlow, .onDeviceNotice: "composer.onDevice.note"
        case .attachmentError: "composer.attachment.error"
        }
    }
}

extension SessionTopTransientNotice: Equatable {
    static func == (lhs: SessionTopTransientNotice, rhs: SessionTopTransientNotice) -> Bool {
        switch (lhs, rhs) {
        case (.receipt(let a), .receipt(let b)): a == b
        case (.enhancingSlow, .enhancingSlow): true
        case (.onDeviceNotice(let a), .onDeviceNotice(let b)): a == b
        case (.attachmentError(let a), .attachmentError(let b)): a == b
        default: false
        }
    }
}

/// The sleek capsule that carries a transient notice under the orb row.
struct SessionTopTransientPill: View {
    let notice: SessionTopTransientNotice
    let onDismiss: () -> Void

    var body: some View {
        content
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(notice.accessibilityIdentifier)
    }

    @ViewBuilder
    private var content: some View {
        switch notice {
        case .receipt(let receipt):
            HStack(spacing: 8) {
                Image(systemName: receipt.allowed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(receipt.allowed ? Theme.running : Theme.failed)
                    .symbolEffect(.bounce, value: receipt.id)
                Text(receipt.text)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(receipt.text))
        case .enhancingSlow(let onCancel):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text("Rewriting the prompt…")
                    .font(.subheadline)
                    .lineLimit(1)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Cancel"))
                .accessibilityIdentifier("session.transient.cancel")
            }
        case .onDeviceNotice(let text):
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.subheadline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                dismissButton
            }
        case .attachmentError(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.failed)
                Text(verbatim: message)
                    .font(.subheadline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Dismiss"))
        .accessibilityIdentifier("session.transient.dismiss")
    }
}

// MARK: - Dock

/// The centered circular Liquid Glass status dock.
struct SessionTopStatusDock<GoalCard: View, PlanCard: View>: View {
    var goal: SessionGoal? = nil
    var plan: SessionPlan? = nil
    var isEditingGoal: Bool = false
    var interactionsCount: Int = 0
    var interactionsSymbol: String = "hand.raised.fill"
    var workspaceGit: WorkspaceGitStatus? = nil
    var workspaceGitDetail: WorkspaceGitDetail? = nil
    var workspaceGitDetailLoading: Bool = false
    var workspaceGitDetailError: String? = nil
    var workspaceGitUnlocked: Bool = true
    var transientNotice: SessionTopTransientNotice? = nil
    let presentation: SessionTopDockPresentation
    var maxCardHeight: CGFloat = 420
    var onTapOrb: (SessionTopOrbKind) -> Void = { _ in }
    var onDismiss: () -> Void = {}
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
    let goalCard: () -> GoalCard
    let planCard: () -> PlanCard

    @Namespace private var dockGlass
    @DrawersStill private var drawersStill
    @State private var interactiveRect: CGRect = .zero

    init(
        goal: SessionGoal? = nil,
        plan: SessionPlan? = nil,
        isEditingGoal: Bool = false,
        interactionsCount: Int = 0,
        interactionsSymbol: String = "hand.raised.fill",
        workspaceGit: WorkspaceGitStatus? = nil,
        workspaceGitDetail: WorkspaceGitDetail? = nil,
        workspaceGitDetailLoading: Bool = false,
        workspaceGitDetailError: String? = nil,
        workspaceGitUnlocked: Bool = true,
        transientNotice: SessionTopTransientNotice? = nil,
        presentation: SessionTopDockPresentation = .collapsed,
        maxCardHeight: CGFloat = 420,
        onTapOrb: @escaping (SessionTopOrbKind) -> Void = { _ in },
        onDismiss: @escaping () -> Void = {},
        onCancelGoalEdit: @escaping () -> Void = {},
        onDismissTransient: @escaping () -> Void = {},
        onRefreshGit: @escaping () -> Void = {},
        onSelectGitFile: @escaping (WorkspaceGitFileEntry) -> Void = { _ in },
        onCopyGitPath: @escaping (String) -> Void = { _ in },
        onAskAboutGitFile: ((String) -> Void)? = nil,
        onOpenGitPaywall: @escaping () -> Void = {},
        onInteractionsExpand: @escaping () -> Void = {},
        onQuestionAnswered: @escaping (String) -> Void = { _ in },
        onApprovalReceipt: ((ComposerReceipt) -> Void)? = nil,
        @ViewBuilder goalCard: @escaping () -> GoalCard,
        @ViewBuilder planCard: @escaping () -> PlanCard,
    ) {
        self.goal = goal
        self.plan = plan
        self.isEditingGoal = isEditingGoal
        self.interactionsCount = interactionsCount
        self.interactionsSymbol = interactionsSymbol
        self.workspaceGit = workspaceGit
        self.workspaceGitDetail = workspaceGitDetail
        self.workspaceGitDetailLoading = workspaceGitDetailLoading
        self.workspaceGitDetailError = workspaceGitDetailError
        self.workspaceGitUnlocked = workspaceGitUnlocked
        self.transientNotice = transientNotice
        self.presentation = presentation
        self.maxCardHeight = maxCardHeight
        self.onTapOrb = onTapOrb
        self.onDismiss = onDismiss
        self.onCancelGoalEdit = onCancelGoalEdit
        self.onDismissTransient = onDismissTransient
        self.onRefreshGit = onRefreshGit
        self.onSelectGitFile = onSelectGitFile
        self.onCopyGitPath = onCopyGitPath
        self.onAskAboutGitFile = onAskAboutGitFile
        self.onOpenGitPaywall = onOpenGitPaywall
        self.onInteractionsExpand = onInteractionsExpand
        self.onQuestionAnswered = onQuestionAnswered
        self.onApprovalReceipt = onApprovalReceipt
        self.goalCard = goalCard
        self.planCard = planCard
    }

    private var visibleKinds: [SessionTopOrbKind] {
        var kinds: [SessionTopOrbKind] = []
        if interactionsCount > 0 { kinds.append(.interactions) }
        if goal != nil || isEditingGoal { kinds.append(.goal) }
        if plan != nil { kinds.append(.plan) }
        if workspaceGit != nil { kinds.append(.git) }
        return kinds
    }

    private var effectivePresentation: SessionTopDockPresentation {
        if let active = presentation.activeKind, !visibleKinds.contains(active) {
            return .collapsed
        }
        return presentation
    }

    var body: some View {
        let effective = effectivePresentation
        VStack(spacing: 8) {
            if !visibleKinds.isEmpty {
                GlassEffectContainer(spacing: 8) {
                    activeContent(effective)
                }
            }
            if let transientNotice {
                SessionTopTransientPill(notice: transientNotice, onDismiss: onDismissTransient)
                    .transition(
                        AsymmetricTransition(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .scale(0.92).combined(with: .opacity),
                        ),
                    )
            }
        }
        .coordinateSpace(.named("session.topDock"))
        .background {
            OutsideWindowTouchObserver(
                excludedLocalRectProvider: { interactiveRect },
                isActive: effective != .collapsed,
                onOutsideTouch: onDismiss,
            )
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(
            Motion.pick(effective == .collapsed ? .mizarMorphOut : .mizarMorphIn),
            value: presentation,
        )
        .animation(.spring(duration: 0.32, bounce: 0.08), value: transientNotice)
        .mizarFeedback(.impact(flexibility: .soft), trigger: presentation)
        .accessibilityAction(.escape) { onDismiss() }
        .accessibilityIdentifier("session.topRow")
    }

    @ViewBuilder
    private func activeContent(_ effective: SessionTopDockPresentation) -> some View {
        if case .expanded(let kind) = effective {
            expandedSlot(kind)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("session.topDock"))
                } action: { interactiveRect = $0 }
        } else {
            orbRow(effective)
        }
    }

    // MARK: Orbs

    private func orbRow(_ effective: SessionTopDockPresentation) -> some View {
        HStack(spacing: 8) {
            ForEach(visibleKinds) { kind in
                if effective == .peek(kind) {
                    peekSlot(kind)
                } else {
                    orbSlot(kind)
                }
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("session.topDock"))
        } action: { interactiveRect = $0 }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func orbSlot(_ kind: SessionTopOrbKind) -> some View {
        switch kind {
        case .interactions: interactionsOrb
        case .goal: goalOrb
        case .plan: planOrb
        case .git: gitOrb
        }
    }

    private func orbButton<Label: View>(
        _ kind: SessionTopOrbKind,
        identifier: String,
        @ViewBuilder label: () -> Label,
    ) -> some View {
        Button {
            onTapOrb(kind)
        } label: {
            label()
                .frame(width: 36, height: 36)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID(kind.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier(identifier)
    }

    private var interactionsOrb: some View {
        orbButton(.interactions, identifier: "session.interactionsChip") {
            ZStack {
                Image(systemName: interactionsSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.waiting)
                Text(verbatim: "\(min(interactionsCount, 99))")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 15, minHeight: 15)
                    .background(
                        interactionsCount > 1 ? Theme.failed : Theme.waiting,
                        in: Capsule(),
                    )
                    .offset(x: 11, y: -11)
            }
        }
        .accessibilityLabel(
            Text(interactionsCount == 1
                ? String(localized: "1 request waiting")
                : String(format: String(localized: "%lld requests waiting"), interactionsCount)),
        )
    }

    private var goalOrb: some View {
        let editing = isEditingGoal
        let symbol: String = {
            if editing { return "pencil" }
            guard let goal else { return "target" }
            switch goal.phase {
            case .active: return "target"
            case .paused: return "pause.circle"
            case .blocked: return "exclamationmark.triangle"
            case .complete: return "checkmark.circle"
            }
        }()
        let color: Color = editing ? Theme.accentText : (goal.map(goalPhaseColor) ?? .secondary)
        return orbButton(.goal, identifier: "session.goalChip") {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
        }
    }

    private var planOrb: some View {
        let progress: CGFloat = {
            guard let plan, !plan.steps.isEmpty else { return 0 }
            return CGFloat(plan.completedCount) / CGFloat(plan.steps.count)
        }()
        return orbButton(.plan, identifier: "session.planChip") {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1.5)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        Theme.accentText,
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round),
                    )
                    .rotationEffect(.degrees(-90))
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(plan?.hasStepInProgress == true ? Theme.accentText : .secondary)
            }
            .frame(width: 30, height: 30)
        }
    }

    private var gitOrb: some View {
        let dirty = (workspaceGit?.files ?? 0) > 0
        return orbButton(.git, identifier: "session.gitChip") {
            ZStack {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(dirty ? Color.primary : Color.secondary)
                if let git = workspaceGit, git.files > 0 {
                    gitIndicator(git)
                        .offset(x: 8, y: -8)
                }
            }
        }
    }

    @ViewBuilder
    private func gitIndicator(_ git: WorkspaceGitStatus) -> some View {
        if git.deletions == 0 {
            Circle()
                .fill(Theme.running)
                .frame(width: 5.5, height: 5.5)
        } else if git.additions > 0 {
            HStack(spacing: 1) {
                Circle().fill(Theme.running).frame(width: 4, height: 4)
                Circle().fill(Theme.failed).frame(width: 4, height: 4)
            }
        } else {
            Circle()
                .fill(Theme.waiting)
                .frame(width: 5.5, height: 5.5)
        }
    }

    // MARK: Peeks

    @ViewBuilder
    private func peekSlot(_ kind: SessionTopOrbKind) -> some View {
        switch kind {
        case .interactions: interactionsPeek
        case .goal: goalPeek
        case .plan: planPeek
        case .git: gitPeek
        }
    }

    private var interactionsPeek: some View {
        Button {
            onTapOrb(.interactions)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: interactionsSymbol)
                    .foregroundStyle(Theme.waiting)
                    .symbolEffect(.pulse, options: .repeat(.continuous), isActive: drawersStill)
                Text(interactionsCount == 1
                    ? String(localized: "1 request waiting")
                    : String(format: String(localized: "%lld requests waiting"), interactionsCount))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(SessionTopOrbKind.interactions.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier("interactions.tucked")
    }

    @ViewBuilder
    private var goalPeek: some View {
        if isEditingGoal {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .foregroundStyle(Theme.accentText)
                Text("Editing goal")
                Button(action: onCancelGoalEdit) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.pressable(scale: 0.88))
                .accessibilityLabel(Text("Cancel editing"))
                .accessibilityIdentifier("composer.goalEditing.cancel")
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID(SessionTopOrbKind.goal.glassID, in: dockGlass)
            .glassEffectTransition(.matchedGeometry)
            .accessibilityIdentifier("session.goalChip")
        } else if let goal {
            if goal.phase == .active {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    goalPeekButton(
                        goal,
                        elapsed: SessionGoalDuration.text(from: goal.createdAt, to: context.date),
                    )
                }
            } else {
                goalPeekButton(
                    goal,
                    elapsed: SessionGoalDuration.text(from: goal.createdAt, to: goal.updatedAt),
                )
            }
        }
    }

    private func goalPeekButton(_ goal: SessionGoal, elapsed: String) -> some View {
        Button {
            onTapOrb(.goal)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: goalPhaseIcon(goal))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(goalPhaseColor(goal))
                Text(goalPhaseLabel(goal))
                Text(elapsed)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(SessionTopOrbKind.goal.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(goalPhaseLabel(goal)), \(elapsed)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("session.goalChip")
    }

    private var planPeek: some View {
        Button {
            onTapOrb(.plan)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(plan?.hasStepInProgress == true ? Theme.accentText : Color.secondary)
                Text(formatPlan(plan))
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(SessionTopOrbKind.plan.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier("session.planChip")
    }

    private var gitPeek: some View {
        Button {
            onTapOrb(.git)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle((workspaceGit?.files ?? 0) > 0 ? Color.primary : Color.secondary)
                if let git = workspaceGit, git.files > 0 {
                    Text(git.files == 1
                        ? String(localized: "1 file")
                        : String(format: String(localized: "%lld files"), git.files))
                        .foregroundStyle(.primary)
                    Text(verbatim: "+\(git.additions)")
                        .foregroundStyle(Theme.running)
                    Text(verbatim: "−\(git.deletions)")
                        .foregroundStyle(Theme.failed)
                } else {
                    Text("Clean")
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(SessionTopOrbKind.git.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier("session.gitChip")
    }

    // MARK: Expanded cards

    private func expandedSlot(_ kind: SessionTopOrbKind) -> some View {
        AppleCardHeightCap(maxHeight: maxCardHeight) {
            ViewThatFits(in: .vertical) {
                expandedContent(kind)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) {
                    expandedContent(kind)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: ConversationAppleMetrics.goalCardRadius, style: .continuous))
        .glassEffect(
            .regular.tint(kind == .interactions ? Theme.waiting.opacity(0.08) : nil),
            in: .rect(cornerRadius: ConversationAppleMetrics.goalCardRadius, style: .continuous),
        )
        .glassEffectID(kind.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier(expandedIdentifier(kind))
    }

    private func expandedIdentifier(_ kind: SessionTopOrbKind) -> String {
        switch kind {
        case .interactions: "session.interactionsChip"
        case .goal: "session.goalChip"
        case .plan: "session.planChip"
        case .git: "session.gitChip"
        }
    }

    @ViewBuilder
    private func expandedContent(_ kind: SessionTopOrbKind) -> some View {
        switch kind {
        case .goal:
            goalCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .plan:
            planCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .git:
            if let workspaceGit {
                SessionWorkspaceGitCard(
                    summary: workspaceGit,
                    detail: workspaceGitDetail,
                    loading: workspaceGitDetailLoading,
                    errorMessage: workspaceGitDetailError,
                    unlocked: workspaceGitUnlocked,
                    onRefresh: onRefreshGit,
                    onSelectFile: onSelectGitFile,
                    onCopyPath: onCopyGitPath,
                    onAskAboutFile: onAskAboutGitFile,
                    onOpenPaywall: onOpenGitPaywall,
                    onCollapse: onDismiss,
                )
            }
        case .interactions:
            InteractionsDock(
                composerFocused: false,
                onExpand: onInteractionsExpand,
                maxHeight: max(120, maxCardHeight - 48),
                onQuestionAnswered: onQuestionAnswered,
                embeddedInTopDock: true,
                onCollapse: onDismiss,
                onApprovalReceipt: onApprovalReceipt,
            )
        }
    }

    // MARK: Formatting

    private func goalPhaseLabel(_ goal: SessionGoal) -> String {
        switch goal.phase {
        case .active: String(localized: "Goal in progress")
        case .paused: String(localized: "Goal paused")
        case .blocked: String(localized: "Goal blocked")
        case .complete: String(localized: "Goal complete")
        }
    }

    private func goalPhaseIcon(_ goal: SessionGoal) -> String {
        switch goal.phase {
        case .active: "target"
        case .paused: "pause.circle"
        case .blocked: "exclamationmark.triangle"
        case .complete: "checkmark.circle"
        }
    }

    private func goalPhaseColor(_ goal: SessionGoal) -> Color {
        switch goal.phase {
        case .active: Theme.accentText
        case .paused: .secondary
        case .blocked: Theme.waiting
        case .complete: Theme.running
        }
    }

    private func formatPlan(_ plan: SessionPlan?) -> String {
        guard let plan else { return String(localized: "Plan") }
        return String(
            format: String(localized: "Plan %lld/%lld"),
            plan.completedCount,
            plan.steps.count,
        )
    }
}
